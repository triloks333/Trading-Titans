import 'dart:math' as math;

/// Single source of truth for estimating F&O prices from the underlying spot.
///
/// The app does not receive live option/future premiums, so every screen
/// (portfolio positions, order history LTP, and the pending-order fill engine)
/// must estimate them the SAME way — otherwise the same contract shows a
/// different price on different screens, and a limit order can fill at a price
/// that doesn't match the displayed LTP. All option pricing now flows through
/// [optionPremium]; all futures pricing through [futurePrice].
class OptionPricing {
  OptionPricing._();

  // Risk-free rate and implied volatility assumptions used across the app.
  static const double _r = 0.065;
  static const double _sigmaStock = 0.24;
  static const double _sigmaIndex = 0.14;

  /// Returns calibrated IV based on whether the underlying is an index or stock.
  static double sigmaFor(String? symbol) {
    if (symbol == null) return _sigmaStock;
    final s = symbol.toUpperCase();
    if (s.contains('NIFTY') || s.contains('SENSEX') || s.contains('BANKEX')) {
      return _sigmaIndex;
    }
    return _sigmaStock;
  }

  /// Volatility per strike implied by the last NSE close, by underlying. Filled by
  /// OptionVolService; empty (so every estimate stays flat) until it loads.
  static final Map<String, List<VolPoint>> _vols = {};

  /// The name NSE lists an underlying's contracts under.
  static String volKey(String underlying) {
    final s = underlying.toUpperCase().trim().replaceFirst(RegExp(r'\.(NS|BO)$'), '');
    return switch (s) {
      '^NSEI' || 'NSEI' || 'NIFTY50' || 'NIFTY 50' => 'NIFTY',
      '^NSEBANK' || 'NSEBANK' || 'BANK NIFTY' => 'BANKNIFTY',
      _ => s,
    };
  }

  static void setVols(String underlying, List<VolPoint> points) => _vols[volKey(underlying)] = points;

  /// The strike's own volatility, else the nearest strike of the same expiry (the
  /// lower on a tie), else null. The order engine picks the same way (pickVol in
  /// supabase/functions/_shared/option_vol.ts), so an order fills at the price shown.
  static double? contractVol(String? underlying, DateTime? expiry, double strike) {
    if (underlying == null || expiry == null) return null;
    final day = expiry.toIso8601String().substring(0, 10);
    VolPoint? best;
    for (final p in _vols[volKey(underlying)] ?? const <VolPoint>[]) {
      if (p.expiry != day) continue;
      if (best == null) {
        best = p;
        continue;
      }
      final gap = (p.strike - strike).abs() - (best.strike - strike).abs();
      if (gap < 0 || (gap == 0 && p.strike < best.strike)) best = p;
    }
    return best?.vol;
  }

  /// Abramowitz-Stegun approximation of the standard normal CDF.
  static double _normalCDF(double x) {
    final t = 1 / (1 + 0.2316419 * x.abs());
    final d = 0.3989422804 * math.exp(-x * x / 2);
    final p = d *
        t *
        (0.31938153 +
            t *
                (-0.356563782 +
                    t * (1.781477937 + t * (-1.821255978 + t * 1.330274429))));
    return x >= 0 ? 1 - p : p;
  }

  /// Black-Scholes option premium. [optionType] is 'CE' or 'PE'. [tYears] is
  /// the time to expiry in years. Returns a value floored at ₹0.05 and rounded
  /// to paise, matching the prior portfolio-screen behaviour exactly.
  static double _blackScholes(
    String optionType,
    double spot,
    double strike,
    double tYears,
    double sigma,
  ) {
    if (spot <= 0 || strike <= 0) return 0.05;
    final intrinsic = optionType.toUpperCase() == 'CE'
        ? math.max(0.0, spot - strike)
        : math.max(0.0, strike - spot);
    if (tYears <= 0) {
      return math.max(0.05, (intrinsic * 100).round() / 100.0);
    }
    final d1 = (math.log(spot / strike) + (_r + 0.5 * sigma * sigma) * tYears) /
        (sigma * math.sqrt(tYears));
    final d2 = d1 - sigma * math.sqrt(tYears);
    double price;
    if (optionType.toUpperCase() == 'CE') {
      price = spot * _normalCDF(d1) - strike * math.exp(-_r * tYears) * _normalCDF(d2);
    } else {
      price = strike * math.exp(-_r * tYears) * _normalCDF(-d2) - spot * _normalCDF(-d1);
    }
    return math.max(0.05, math.max(intrinsic, (price * 100).round() / 100.0));
  }

  /// Calculates Black-Scholes Delta for option sensitivity to underlying movements.
  static double delta({
    required String optionType,
    required double spot,
    required double strike,
    required double daysToExpiry,
    String? symbol,
    DateTime? expiry,
    double? sigma,
  }) {
    if (spot <= 0 || strike <= 0) return 0.0;
    if (daysToExpiry <= 0) {
      if (optionType.toUpperCase() == 'CE') {
        return spot > strike ? 1.0 : 0.0;
      } else {
        return spot < strike ? -1.0 : 0.0;
      }
    }
    final tYears = math.max(0.0001, daysToExpiry) / 365.0;
    final sig = sigma ?? contractVol(symbol, expiry, strike) ?? sigmaFor(symbol);
    final d1 = (math.log(spot / strike) + (_r + 0.5 * sig * sig) * tYears) /
        (sig * math.sqrt(tYears));
    if (optionType.toUpperCase() == 'CE') {
      return _normalCDF(d1).clamp(0.0, 1.0);
    } else {
      return (_normalCDF(d1) - 1.0).clamp(-1.0, 0.0);
    }
  }

  /// Standard normal density.
  static double _normalPDF(double x) => 0.3989422804014327 * math.exp(-x * x / 2);

  /// Delta, gamma, theta (per calendar day) and vega (per 1 point of IV) for ONE
  /// unit of the option, from the same Black-Scholes inputs as [optionPremium].
  ///
  /// Theta is per day so a user reads "you lose ₹12 a day to time"; vega per 1%
  /// IV so "IV up 1 point adds ₹8". At or past expiry every Greek but delta is 0.
  static Greeks greeks({
    required String optionType,
    required double spot,
    required double strike,
    required double daysToExpiry,
    String? symbol,
    DateTime? expiry,
    double? sigma,
  }) {
    final isCall = optionType.toUpperCase() == 'CE';
    final d = delta(optionType: optionType, spot: spot, strike: strike, daysToExpiry: daysToExpiry, symbol: symbol, expiry: expiry, sigma: sigma);
    if (spot <= 0 || strike <= 0 || daysToExpiry <= 0) return Greeks(delta: d, gamma: 0, theta: 0, vega: 0);
    final t = math.max(0.0001, daysToExpiry) / 365.0;
    final sig = sigma ?? contractVol(symbol, expiry, strike) ?? sigmaFor(symbol);
    final sqrtT = math.sqrt(t);
    final d1 = (math.log(spot / strike) + (_r + 0.5 * sig * sig) * t) / (sig * sqrtT);
    final d2 = d1 - sig * sqrtT;
    final pdf = _normalPDF(d1);
    final gamma = pdf / (spot * sig * sqrtT);
    final vega = spot * pdf * sqrtT / 100;
    final common = -(spot * pdf * sig) / (2 * sqrtT);
    final carry = _r * strike * math.exp(-_r * t);
    final thetaYear = isCall ? common - carry * _normalCDF(d2) : common + carry * _normalCDF(-d2);
    return Greeks(delta: d, gamma: gamma, theta: thetaYear / 365, vega: vega);
  }

  /// Estimated option premium for the given [spot], [strike] and [optionType]
  /// at [daysToExpiry] days from now.
  static double optionPremium({
    required String optionType,
    required double spot,
    required double strike,
    required double daysToExpiry,
    String? symbol,
    DateTime? expiry,
    double? sigma,
  }) {
    final tYears = math.max(0.0001, daysToExpiry) / 365.0;
    final sig = sigma ?? contractVol(symbol, expiry, strike) ?? sigmaFor(symbol);
    return _blackScholes(optionType, spot, strike, tYears, sig);
  }

  /// Volatility the order engine fills options at (execute-pending-orders) when NSE
  /// has no recent close for the contract's expiry. An open position is marked at the same one, or it shows a gain or loss the
  /// moment it is opened that no exit would ever pay.
  static const double _sigmaFill = 0.25;

  /// What one unit of an open F&O position is worth now, given the price of the
  /// share or index it is written on ([spot]), never of the contract itself.
  ///
  /// Without a usable [spot] the position is held at [entryPrice], so it shows
  /// no gain or loss. Pricing a put off a missing (zero) spot would value it at
  /// its full strike.
  static double positionMark({
    required String instrumentType,
    required String optionType,
    required double strike,
    required double? spot,
    required double daysToExpiry,
    required double entryPrice,
    String? underlying,
    DateTime? expiry,
  }) {
    if (spot == null || !spot.isFinite || spot <= 0) return entryPrice;
    if (instrumentType == 'FUTURE') return futurePrice(spot: spot, daysToExpiry: daysToExpiry);
    if (strike <= 0) return entryPrice;
    return optionPremium(
        optionType: optionType,
        spot: spot,
        strike: strike,
        daysToExpiry: daysToExpiry,
        sigma: contractVol(underlying, expiry, strike) ?? _sigmaFill);
  }

  /// Estimated futures price = spot adjusted by the cost-of-carry to expiry.
  static double futurePrice({
    required double spot,
    required double daysToExpiry,
  }) {
    if (spot <= 0) return spot;
    if (daysToExpiry <= 0) return spot;
    return spot * (1.0 + _r * (daysToExpiry / 365.0));
  }
}

/// One strike's volatility. [expiry] is YYYY-MM-DD.
typedef VolPoint = ({String expiry, double strike, double vol});

/// Option sensitivities for one unit. Multiply by signed quantity for a position.
class Greeks {
  final double delta, gamma, theta, vega;
  const Greeks({required this.delta, required this.gamma, required this.theta, required this.vega});

  static const zero = Greeks(delta: 0, gamma: 0, theta: 0, vega: 0);

  Greeks operator +(Greeks o) => Greeks(delta: delta + o.delta, gamma: gamma + o.gamma, theta: theta + o.theta, vega: vega + o.vega);
  Greeks scale(double k) => Greeks(delta: delta * k, gamma: gamma * k, theta: theta * k, vega: vega * k);
}
