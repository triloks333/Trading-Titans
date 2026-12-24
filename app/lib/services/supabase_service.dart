import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/user.dart' as app_models;
import '../models/portfolio.dart';
import '../models/order.dart';
import '../models/quote.dart';
import '../models/position_model.dart';
import '../models/price_alert.dart';
import '../models/challenge.dart';
import '../core/fo_symbol.dart';
import '../core/market_hours.dart';
import '../core/option_pricing.dart';
import '../core/app_constants.dart';
import 'avatar_store.dart';
import 'currency_service.dart';
import 'market_service.dart';
import 'option_vol_service.dart';
import 'fo_instruments_service.dart';
import 'firebase_service.dart';
import 'diagnostics_service.dart';
import 'plan_service.dart' show PlanOption, PaymentSession, PlanLimitException, PlanFeature;

class SupabaseService {
  static final SupabaseService _instance = SupabaseService._internal();
  factory SupabaseService() => _instance;
  SupabaseService._internal();

  final SupabaseClient client = Supabase.instance.client;

  Map<String, dynamic>? _activeChargeConfig;
  String? _activeChargeConfigId;

  static const Map<String, dynamic> defaultChargeRates = {
    "equity_brokerage_rate": 0.0005,
    "equity_brokerage_max": 20.00,
    "fo_brokerage_flat": 20.00,
    "stamp_duty_delivery": 0.00015,
    "stamp_duty_intraday": 0.00003,
    "stamp_duty_options": 0.00003,
    "stamp_duty_futures": 0.00002,
    "stt_delivery": 0.001,
    "stt_intraday_sell": 0.00025,
    "stt_options_sell": 0.000625,
    "stt_futures_sell": 0.000125,
    "exchange_delivery": 0.0000322,
    "exchange_options": 0.00053,
    "exchange_futures": 0.000019,
    "gst_rate": 0.18,
    "clearing_fee_rate": 0.000002,
    "sebi_regulatory_fee_rate": 0.000001,
    "turnover_tax_rate": 0.000001,
    "dp_charges_flat": 13.50,
    "other_broker_fee_flat": 0.0
  };

  Future<void> fetchActiveChargeConfig() async {
    try {
      final res = await client
          .from('charge_configurations')
          .select('id, config')
          .order('effective_from', ascending: false)
          .limit(1)
          .maybeSingle();
      if (res != null) {
        _activeChargeConfigId = res['id'] as String?;
        _activeChargeConfig = Map<String, dynamic>.from(res['config'] as Map);
      }
    } catch (e) {
      debugPrint('Failed to load charge configurations: $e');
    }
  }

  Map<String, double> calculateTransactionCharges({
    required String instrumentType,
    required String side,
    required double quantity,
    required double price,
    required bool isIntraday,
  }) {
    final config = _activeChargeConfig ?? defaultChargeRates;
    final totalValue = price * quantity;

    double brokerage = 0.0;
    double stampDuty = 0.0;
    double stt = 0.0;
    double exchangeCharges = 0.0;

    if (instrumentType == 'EQUITY') {
      final rate = (config['equity_brokerage_rate'] as num?)?.toDouble() ?? 0.0005;
      final maxB = (config['equity_brokerage_max'] as num?)?.toDouble() ?? 20.0;
      brokerage = totalValue * rate;
      if (brokerage > maxB) brokerage = maxB;

      if (side == 'buy') {
        final sdRate = isIntraday
            ? ((config['stamp_duty_intraday'] as num?)?.toDouble() ?? 0.00003)
            : ((config['stamp_duty_delivery'] as num?)?.toDouble() ?? 0.00015);
        stampDuty = totalValue * sdRate;
      }

      if (isIntraday) {
        if (side == 'sell') {
          final sttRate = (config['stt_intraday_sell'] as num?)?.toDouble() ?? 0.00025;
          stt = totalValue * sttRate;
        }
      } else {
        final sttRate = (config['stt_delivery'] as num?)?.toDouble() ?? 0.001;
        stt = totalValue * sttRate;
      }

      final exRate = (config['exchange_delivery'] as num?)?.toDouble() ?? 0.0000322;
      exchangeCharges = totalValue * exRate;

    } else if (instrumentType == 'FUTURE') {
      brokerage = (config['fo_brokerage_flat'] as num?)?.toDouble() ?? 20.0;

      if (side == 'buy') {
        final sdRate = (config['stamp_duty_futures'] as num?)?.toDouble() ?? 0.00002;
        stampDuty = totalValue * sdRate;
      }

      if (side == 'sell') {
        final sttRate = (config['stt_futures_sell'] as num?)?.toDouble() ?? 0.000125;
        stt = totalValue * sttRate;
      }

      final exRate = (config['exchange_futures'] as num?)?.toDouble() ?? 0.000019;
      exchangeCharges = totalValue * exRate;

    } else if (instrumentType == 'OPTION') {
      brokerage = (config['fo_brokerage_flat'] as num?)?.toDouble() ?? 20.0;

      if (side == 'buy') {
        final sdRate = (config['stamp_duty_options'] as num?)?.toDouble() ?? 0.00003;
        stampDuty = totalValue * sdRate;
      }

      if (side == 'sell') {
        final sttRate = (config['stt_options_sell'] as num?)?.toDouble() ?? 0.000625;
        stt = totalValue * sttRate;
      }

      final exRate = (config['exchange_options'] as num?)?.toDouble() ?? 0.00053;
      exchangeCharges = totalValue * exRate;
    }

    final clearingFeeRate = (config['clearing_fee_rate'] as num?)?.toDouble() ?? 0.000002;
    final sebiFeeRate = (config['sebi_regulatory_fee_rate'] as num?)?.toDouble() ?? 0.000001;
    final turnoverTaxRate = (config['turnover_tax_rate'] as num?)?.toDouble() ?? 0.000001;
    final dpChargesFlat = (config['dp_charges_flat'] as num?)?.toDouble() ?? 13.50;
    final otherBrokerFeeFlat = (config['other_broker_fee_flat'] as num?)?.toDouble() ?? 0.0;

    final clearingFee = totalValue * clearingFeeRate;
    final sebiRegulatoryFee = totalValue * sebiFeeRate;
    final turnoverTax = totalValue * turnoverTaxRate;
    final dpCharges = (instrumentType == 'EQUITY' && side == 'sell' && !isIntraday) ? dpChargesFlat : 0.0;
    final otherBrokerFee = otherBrokerFeeFlat;

    final gstRate = (config['gst_rate'] as num?)?.toDouble() ?? 0.18;
    final gst = (brokerage + exchangeCharges + clearingFee + sebiRegulatoryFee + turnoverTax + otherBrokerFee) * gstRate;

    final taxCharges = stt + exchangeCharges + gst + clearingFee + sebiRegulatoryFee + turnoverTax;
    final totalCharges = brokerage + stampDuty + taxCharges + dpCharges + otherBrokerFee;

    return {
      'brokerage': (brokerage * 100).roundToDouble() / 100.0,
      'stamp_duty': (stampDuty * 100).roundToDouble() / 100.0,
      'stt': (stt * 100).roundToDouble() / 100.0,
      'exchange_charges': (exchangeCharges * 100).roundToDouble() / 100.0,
      'clearing_fee': (clearingFee * 100).roundToDouble() / 100.0,
      'sebi_regulatory_fee': (sebiRegulatoryFee * 100).roundToDouble() / 100.0,
      'turnover_tax': (turnoverTax * 100).roundToDouble() / 100.0,
      'dp_charges': (dpCharges * 100).roundToDouble() / 100.0,
      'other_broker_fee': (otherBrokerFee * 100).roundToDouble() / 100.0,
      'gst': (gst * 100).roundToDouble() / 100.0,
      'tax_charges': (taxCharges * 100).roundToDouble() / 100.0,
      'total_charges': (totalCharges * 100).roundToDouble() / 100.0,
    };
  }

  Future<void> _saveCache(String key, String jsonStr) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonStr);
    } catch (_) {}
  }

  Future<String?> _readCache(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } catch (_) {
      return null;
    }
  }

  Future<List<Holding>> getCachedHoldings() async {
    final user = currentUser;
    if (user == null) return [];
    final jsonStr = await _readCache('holdings_${user.id}');
    if (jsonStr == null) return [];
    try {
      final decoded = jsonDecode(jsonStr) as List;
      return decoded
          .map((e) => Holding.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<Quote>> getCachedWatchlist() async {
    final user = currentUser;
    if (user == null) return [];
    final jsonStr = await _readCache('watchlist_${user.id}');
    if (jsonStr == null) return [];
    try {
      final decoded = jsonDecode(jsonStr) as List;
      return decoded
          .map((e) => Quote.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<Quote>> getCachedMarketOverview() async {
    final jsonStr = await _readCache('market_overview');
    if (jsonStr == null) return [];
    try {
      final decoded = jsonDecode(jsonStr) as List;
      return decoded
          .map((e) => Quote.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<app_models.User?> getCachedUserProfile() async {
    final user = currentUser;
    if (user == null) return null;
    final jsonStr = await _readCache('user_profile_${user.id}');
    if (jsonStr == null) return null;
    try {
      return app_models.User.fromJson(
        jsonDecode(jsonStr) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> initialize() async {
    if (client.auth.currentSession == null) {
      return;
    }
    await getUserProfile();
    await fetchActiveChargeConfig();
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String name,
    String? referralCode,
  }) async {
    String? referredById;
    if (referralCode != null && referralCode.trim().isNotEmpty) {
      final codeUpper = referralCode.trim().toUpperCase();
      // profiles is no longer world-readable; resolve the referrer via a
      // SECURITY DEFINER RPC that only returns the id for a valid code.
      final referrerId = await client.rpc(
        'get_referrer_id_by_code',
        params: {'p_code': codeUpper},
      );
      if (referrerId == null) {
        throw Exception(
          'Invalid referral code. Please check the code and try again.',
        );
      }
      referredById = referrerId as String;
    }

    final Map<String, dynamic> userData = {};
    // Name is optional now. When omitted, handle_new_user() falls back to the
    // email prefix, so don't send an empty string (which would override that).
    if (name.trim().isNotEmpty) {
      userData['name'] = name.trim();
    }
    if (referredById != null) {
      userData['referred_by'] = referredById;
    }

    final response = await client.auth.signUp(
      email: email,
      password: password,
      data: userData,
    );

    return response;
  }

  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    return await client.auth.signInWithPassword(
      email: email,
      password: password,
    );
  }

  /// Signs out of THIS device only.
  ///
  /// [SignOutScope.local] matters: the SDK default is `global`, which revokes
  /// every refresh token the account has. That made signing out of the app also
  /// sign the user out of the web app, and the web app sign them out of the
  /// phone. Nobody expects logging out on one device to end their session on
  /// another.
  ///
  /// `global` is still the right tool for "sign out everywhere" after a password
  /// change or a suspected compromise — a separate, deliberate action, not this.
  /// Kept in step with `signOut()` in web/src/lib/auth.tsx.
  Future<void> signOut() async {
    await client.auth.signOut(scope: SignOutScope.local);
  }

  /// Applies a referral code to the currently signed-in user via the
  /// idempotent `apply_referral_code` RPC. Used for OAuth (Google) signups,
  /// where the referral cannot be passed through auth signUp metadata.
  ///
  /// Returns true only when the referral was actually applied (credited).
  /// Safe to call more than once: the RPC no-ops when the user is already
  /// referred or the new-signup window has passed.
  Future<bool> applyReferralCode(String code) async {
    final result = await client.rpc(
      'apply_referral_code',
      params: {'p_code': code.trim()},
    );
    if (result is Map && result['applied'] == true) return true;
    return false;
  }

  /// Finalises a guest → permanent conversion server-side: syncs the profile's
  /// email (and name, if it is still the placeholder) from the identity that
  /// was just attached, and credits the one-time ₹6,000 top-up.
  ///
  /// `converted` is false while the identity is not fully attached yet — an
  /// email change that has not been confirmed, for instance. That is an
  /// ordinary state, not an error.
  ///
  /// `bonus` is 0 for an account that was already converted, or that belongs to
  /// the guest cohort from before the ₹5,000 starting balance (they already
  /// hold ₹11,000). Safe to call repeatedly: the RPC is guarded by
  /// profiles.converted_at, so the bonus can only ever be paid once.
  Future<({bool converted, num bonus})> convertGuestAccount() async {
    DiagnosticsService.noteDbCall('rpc.convert_guest_account');
    final result = await client.rpc('convert_guest_account');
    final map = result is Map ? result : const <String, dynamic>{};
    final bonus = map['bonus'];
    return (
      converted: map['converted'] == true,
      bonus: bonus is num ? bonus : 0,
    );
  }

  User? get currentUser => client.auth.currentUser;

  Future<app_models.User?> getUserProfile() async {
    final user = currentUser;
    if (user == null) return null;

    try {
      DiagnosticsService.noteDbCall('profiles.select');
      var profile = await client
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      // Self-heal: a signed-in user with no profile row would otherwise be
      // stuck at login (this is exactly what stranded an early user whose row
      // was dropped by a maintenance op). ensure_profile() recreates a default
      // profile server-side and logs the event, then we re-fetch once.
      if (profile == null) {
        try {
          await client.rpc('ensure_profile');
          profile = await client
              .from('profiles')
              .select()
              .eq('id', user.id)
              .maybeSingle();
        } catch (e) {
          debugPrint('ensure_profile self-heal failed: $e');
        }
        if (profile == null) return null;
      }

      final parsed = app_models.User.fromJson(
        Map<String, dynamic>.from(profile as Map),
      );
      await _saveCache('user_profile_${user.id}', jsonEncode(parsed.toJson()));
      return parsed;
    } catch (e) {
      // Offline / DNS failure: degrade gracefully to last cached profile.
      if (FirebaseService.isTransientNetworkError(e)) {
        debugPrint('getUserProfile offline, using cache: $e');
        return getCachedUserProfile();
      }
      rethrow;
    }
  }

  Future<Map<String, String>> getAppVersionConfig() async {
    try {
      DiagnosticsService.noteDbCall('app_config.select');
      final data = await client.from('app_config').select('key, value');
      final Map<String, String> config = {};
      for (final row in (data as List<dynamic>)) {
        final r = Map<String, dynamic>.from(row as Map);
        final k = r['key']?.toString();
        final v = r['value']?.toString();
        if (k != null && v != null) {
          config[k] = v;
        }
      }
      return config;
    } catch (e) {
      debugPrint('Error getting app version config: $e');
      rethrow;
    }
  }

  /// Returns the user's orders, newest first.
  ///
  /// With [onIstDate] null this returns the most recent [limit] orders across
  /// all time — the behaviour the wallet and autopsy screens rely on.
  ///
  /// With [onIstDate] set, only orders created on that IST calendar day are
  /// returned (see [MarketHours.istDayRangeUtc] for why the boundary is IST and
  /// not the device timezone). When that day is today, orders still `pending`
  /// from an earlier day are included as well: `expire_pending_stock_orders()`
  /// excludes crypto, so a crypto limit order stays live indefinitely, and
  /// date-scoping it out of the current view would hide the only Edit/Cancel
  /// controls it has.
  Future<List<Order>> getOrders({int limit = 50, DateTime? onIstDate}) async {
    await executePendingOrders();
    final user = currentUser;
    if (user == null) return [];

    try {
      DiagnosticsService.noteDbCall('orders.select');
      var filter = client.from('orders').select().eq('user_id', user.id);
      if (onIstDate != null) {
        final range = MarketHours.istDayRangeUtc(onIstDate);
        final startIso = range.start.toIso8601String();
        if (onIstDate == MarketHours.istDate()) {
          // No upper bound needed for today, so one OR covers "created today"
          // plus any still-live pending order carried over from a past day.
          filter = filter.or('created_at.gte.$startIso,status.eq.pending');
        } else {
          filter = filter
              .gte('created_at', startIso)
              .lt('created_at', range.end.toIso8601String());
        }
      }
      final data = await filter
          .order('created_at', ascending: false)
          .limit(limit);

      return (data as List<dynamic>)
          .map((e) => Order.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      // Offline / DNS failure: return empty list instead of crashing the UI.
      if (FirebaseService.isTransientNetworkError(e)) {
        debugPrint('getOrders offline: $e');
        return [];
      }
      rethrow;
    }
  }

  /// Settles expired option positions automatically.
  /// - ITM options: auto-exercised, intrinsic value credited/debited to wallet
  /// - OTM options: expire worthless, position removed
  Future<void> settleExpiredDerivatives() async {
    // Step 3: expiry settlement is server-side (settle-expired-positions cron).
    if (_serverExecOnly) return;
    final user = currentUser;
    if (user == null) return;

    final today = DateTime.now();
    final todayStr = '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';

    // Find all active derivative positions in fo_positions with expiry_date <= today
    final expiredOptionRows = await client
        .from('fo_positions')
        .select()
        .eq('user_id', user.id)
        .eq('is_settled', false)
        .eq('instrument_type', 'OPTION')
        .lte('expiry_date', todayStr);

    final expiredFutureRows = await client
        .from('fo_positions')
        .select()
        .eq('user_id', user.id)
        .eq('is_settled', false)
        .eq('instrument_type', 'FUTURE')
        .lte('expiry_date', todayStr);

    final allExpired = [
      ...(expiredOptionRows as List<dynamic>),
      ...(expiredFutureRows as List<dynamic>).where((r) {
        // For PERPETUAL futures, never auto-expire
        final expiry = (r as Map)['expiry_date'] as String? ?? '';
        return expiry != 'PERPETUAL' && expiry.isNotEmpty;
      }),
    ];

    if (allExpired.isEmpty) return;

    final profile = await getUserProfile();
    if (profile == null) return;
    double walletBalance = profile.walletBalance;
    double totalRealizedPnl = profile.totalRealizedPnl;

    for (final raw in allExpired) {
      final row = Map<String, dynamic>.from(raw as Map);
      final positionId = row['id'] as String;
      final symbol = row['symbol'] as String;
      final market = 'stock';
      final netQty = (row['net_qty'] as num).toDouble();
      final lotSize = (row['lot_size'] as num?)?.toDouble() ?? 1.0;
      final double quantity = netQty * lotSize;
      final avgPrice = (row['avg_entry_price'] as num).toDouble();
      final instType = row['instrument_type'] as String? ?? 'OPTION';
      final optionType = row['option_type'] as String? ?? 'CE';
      final strikePrice = (row['strike_price'] as num?)?.toDouble() ?? 0.0;
      final expiryDate = row['expiry_date'] as String? ?? todayStr;
      final blockedMargin = (row['margin_blocked'] as num?)?.toDouble() ?? 0.0;

      // Get the underlying spot price for settlement
      final underlyingSymbol = foUnderlying(symbol);

      double spotPrice = avgPrice; // fallback
      try {
        final quote = await MarketService.quote(underlyingSymbol, market);
        if (quote != null) spotPrice = quote.price;
      } catch (_) {}

      double settlementPnl = 0.0;
      double walletChange = 0.0;
      double premiumReceivedLogVal = 0.0;
      String orderName = '';
      String notifTitle = '';
      String notifBody = '';
      String settlementType = 'OTM';
      double intrinsicValue = 0.0;

      if (instType == 'FUTURE') {
        // ── FUTURES SETTLEMENT ──
        // Futures settle at the closing spot price
        // Long: P&L = (spotPrice - avgPrice) × quantity
        // Short: P&L = (avgPrice - spotPrice) × |quantity|
        if (quantity > 0) {
          settlementPnl = (spotPrice - avgPrice) * quantity;
        } else {
          settlementPnl = (avgPrice - spotPrice) * quantity.abs();
        }

        orderName = 'Futures Expiry Settlement';
        notifTitle = 'Futures Expired';
        notifBody = '$symbol expired. Settlement P&L: ${settlementPnl >= 0 ? '+' : ''}₹${settlementPnl.toStringAsFixed(2)}';
        settlementType = 'FUTURE_EXPIRY';

        // Return the blocked margin + P&L to wallet
        walletChange = blockedMargin + settlementPnl;
        walletBalance += walletChange;

      } else {
        // ── OPTIONS SETTLEMENT ──
        if (optionType == 'CE') {
          intrinsicValue = (spotPrice - strikePrice).clamp(0.0, double.infinity);
        } else {
          intrinsicValue = (strikePrice - spotPrice).clamp(0.0, double.infinity);
        }

        final bool isITM = intrinsicValue > 0;
        settlementType = isITM ? 'ITM' : 'OTM';

        if (quantity > 0) {
          // Long Option (buyer)
          // Realized P&L is (intrinsicValue - avgPrice) * quantity
          settlementPnl = (intrinsicValue - avgPrice) * quantity;
          // Wallet change: credit the full intrinsic value (since premium was already debited at entry)
          walletChange = intrinsicValue * quantity;
        } else {
          // Short Option (writer)
          // Realized P&L is (avgPrice - intrinsicValue) * quantity.abs()
          settlementPnl = (avgPrice - intrinsicValue) * quantity.abs();
          // Wallet change: release blocked margin and debit/pay the intrinsic value
          walletChange = blockedMargin - (intrinsicValue * quantity.abs());
          premiumReceivedLogVal = avgPrice * quantity.abs();
        }

        walletBalance += walletChange;
        orderName = '${isITM ? "ITM" : "OTM"} Expiry Settlement';
        notifTitle = isITM ? 'Option Exercised (ITM)' : 'Option Expired (OTM)';
        notifBody = isITM
            ? '$symbol expired ITM. Settlement P&L: ₹${settlementPnl.toStringAsFixed(2)}'
            : '$symbol expired OTM. Premium lost: ₹${(avgPrice * quantity.abs()).toStringAsFixed(2)}';
      }

      if (_activeChargeConfig == null) {
        await fetchActiveChargeConfig();
      }

      final Map<String, double> charges = (market == 'stock')
          ? calculateTransactionCharges(
              instrumentType: instType,
              side: quantity > 0 ? 'sell' : 'buy',
              quantity: quantity.abs(),
              price: spotPrice,
              isIntraday: false,
            )
          : {
              'brokerage': 0.0,
              'stamp_duty': 0.0,
              'tax_charges': 0.0,
              'total_charges': 0.0,
            };
      final totalCharges = charges['total_charges'] ?? 0.0;
      walletBalance -= totalCharges;
      walletChange -= totalCharges;

      totalRealizedPnl += settlementPnl - totalCharges;

      // Record the settlement as a closed order (shows in Order History)
      try {
        await client.from('orders').insert({
          'user_id': user.id,
          'symbol': symbol,
          'name': orderName,
          'market': market,
          'side': quantity > 0 ? 'sell' : 'buy',
          'quantity': quantity.abs(),
          'price': spotPrice,
          'total': spotPrice * quantity.abs(),
          'realized_pnl': settlementPnl,
          'status': 'executed',
          'order_type': 'expiry_settlement',
          'instrument_type': instType,
          'strike_price': instType == 'OPTION' ? strikePrice : null,
          'option_type': instType == 'OPTION' ? optionType : null,
          'expiry_date': expiryDate,
          'executed_at': DateTime.now().toUtc().toIso8601String(),
          'charge_config_id': _activeChargeConfigId,
          'brokerage': charges['brokerage'],
          'stamp_duty': charges['stamp_duty'],
          'tax_charges': charges['tax_charges'],
          'total_charges': totalCharges,
        });

        // Insert immutable settlement ledger entry
        await client.from('settlement_ledger').insert({
          'user_id': user.id,
          'position_id': positionId,
          'symbol': symbol,
          'instrument_type': instType,
          'option_type': instType == 'OPTION' ? optionType : null,
          'strike_price': instType == 'OPTION' ? strikePrice : null,
          'expiry_date': expiryDate,
          'quantity': quantity.abs(),
          'avg_price': avgPrice,
          'settlement_type': settlementType,
          'intrinsic_value': instType == 'OPTION' ? intrinsicValue : 0.0,
          'premium_received': premiumReceivedLogVal,
          'margin_released': blockedMargin,
          'wallet_change': walletChange,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
        });

        // Create notification
        await client.from('notifications').insert({
          'user_id': user.id,
          'title': notifTitle,
          'body': notifBody,
          'is_read': false,
          'action_type': 'expiry',
          'action_data': {'symbol': symbol, 'market': market},
        });
      } catch (_) {}

      // Settle the expired position in fo_positions
      await client.from('fo_positions').update({
        'is_settled': true,
        'settled_at': DateTime.now().toUtc().toIso8601String(),
        'settlement_price': spotPrice,
        'realized_pnl': settlementPnl,
      }).eq('id', positionId);
    }

    // Update wallet balance and total realized P&L
    await client
        .from('profiles')
        .update({
          'wallet_balance': walletBalance,
          'total_realized_pnl': totalRealizedPnl,
        })
        .eq('id', user.id);
  }

  Future<List<FoPosition>> getFoPositions() async {
    final user = currentUser;
    if (user == null) return [];

    try {
      final response = await client
          .from('fo_positions')
          .select()
          .eq('user_id', user.id)
          .eq('is_settled', false);

      final positions = (response as List<dynamic>)
          .map((e) => FoPosition.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();

      return positions;
    } catch (e) {
      debugPrint('Error getting F&O positions: $e');
      return [];
    }
  }

  /// The user's newest filled order on one side of [symbol], or null if there is
  /// none. Throws when it can't be read, so a caller never mistakes a failed
  /// read for "no such trade".
  Future<Order?> latestFill({required String symbol, required String market, required String side}) async {
    final user = currentUser;
    if (user == null) return null;
    final row = await client
        .from('orders')
        .select()
        .eq('user_id', user.id)
        .eq('symbol', symbol)
        .eq('market', market)
        .eq('side', side)
        .eq('status', 'executed')
        .order('executed_at', ascending: false)
        .limit(1)
        .maybeSingle();
    return row == null ? null : Order.fromJson(row);
  }

  /// Whether the signed-in user has ever placed an order. One indexed row read,
  /// for the home screen's "finish your first trade" card. Errs on true, so a
  /// failed read never shows the card to someone who has traded.
  Future<bool> hasAnyOrder() async {
    final user = currentUser;
    if (user == null) return true;
    try {
      DiagnosticsService.noteDbCall('orders.select_one');
      final rows = await client.from('orders').select('id').eq('user_id', user.id).limit(1);
      return (rows as List).isNotEmpty;
    } catch (_) {
      return true;
    }
  }

  Future<List<Holding>> getHoldings() async {
    DiagnosticsService.noteDbCall('holdings+fo_positions.select');
    await Future.wait([
      settleExpiredDerivatives(),
      executePendingOrders(),
    ]);
    final user = currentUser;
    if (user == null) return [];

    final now = DateTime.now();
    final localTodayStart = DateTime(now.year, now.month, now.day);
    final todayStartStr = localTodayStart.toUtc().toIso8601String();

    String holdingKey(String symbol, String market) => '$symbol\x1F$market';

    final recentOrdersRaw = await client
        .from('orders')
        .select('symbol, market, quantity, price, side, name, realized_pnl, total_charges')
        .eq('user_id', user.id)
        .eq('status', 'executed')
        .gte('executed_at', todayStartStr);

    final todayBuys = <String, double>{};
    final todayBuyCost = <String, double>{};
    final todaySells = <String, double>{};
    final todaySellCost = <String, double>{};
    final todayRealizedPnl = <String, double>{};
    final symbolNames = <String, String>{};

    for (final raw in (recentOrdersRaw as List<dynamic>)) {
      final r = Map<String, dynamic>.from(raw as Map);
      final symbol = r['symbol'] as String? ?? '';
      final market = r['market'] as String? ?? 'stock';
      final key = holdingKey(symbol, market);
      final q = (r['quantity'] as num).toDouble();
      final p = (r['price'] as num).toDouble();
      final side = r['side'] as String? ?? 'buy';
      final name = r['name'] as String? ?? symbol;
      final relPnl = (r['realized_pnl'] as num?)?.toDouble() ?? 0.0;
      final totalCharges = (r['total_charges'] as num?)?.toDouble() ?? 0.0;

      symbolNames[key] = name;

      if (side == 'buy') {
        todayBuys[key] = (todayBuys[key] ?? 0.0) + q;
        todayBuyCost[key] = (todayBuyCost[key] ?? 0.0) + (q * p);
      } else if (side == 'sell') {
        todaySells[key] = (todaySells[key] ?? 0.0) + q;
        todaySellCost[key] = (todaySellCost[key] ?? 0.0) + (q * p);
      }
      
      todayRealizedPnl[key] = (todayRealizedPnl[key] ?? 0.0) + relPnl - totalCharges;
    }

    final List<dynamic> rows = [];
    try {
      final rawHoldings = await client.from('holdings').select().eq('user_id', user.id);
      rows.addAll(rawHoldings as List<dynamic>);
    } catch (e) {
      debugPrint('Error loading holdings: $e');
    }

    try {
      final rawFoPositions = await client
          .from('fo_positions')
          .select()
          .eq('user_id', user.id)
          .eq('is_settled', false);
      for (final foRow in (rawFoPositions as List<dynamic>)) {
        final f = Map<String, dynamic>.from(foRow as Map);
        final netQty = (f['net_qty'] as num?)?.toDouble() ?? 0.0;
        final lotSize = (f['lot_size'] as num?)?.toDouble() ?? 1.0;
        final avgEntryPrice = (f['avg_entry_price'] as num?)?.toDouble() ?? 0.0;
        final symbol = f['symbol'] as String? ?? '';
        
        rows.add({
          'id': f['id'],
          'user_id': f['user_id'],
          'symbol': symbol,
          'market': 'stock',
          'quantity': netQty * lotSize,
          'avg_price': avgEntryPrice,
          'name': symbol,
          'instrument_type': f['instrument_type'],
          'strike_price': f['strike_price'],
          'option_type': f['option_type'],
          'expiry_date': f['expiry_date'],
          'product_type': 'NRML',
          'margin_blocked': f['margin_blocked'],
          'created_at': f['created_at'],
        });
      }
    } catch (e) {
      debugPrint('Error merging F&O positions: $e');
    }

    final results = <Holding>[];
    final activeKeys = <String>{};
    final activeHoldingsMap = <String, Map<String, dynamic>>{};

    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final symbol = row['symbol'] as String? ?? '';
      final market = row['market'] as String? ?? 'stock';
      final key = holdingKey(symbol, market);
      activeKeys.add(key);
      activeHoldingsMap[key] = row;
    }

    final allKeys = {...activeKeys, ...todayBuys.keys, ...todaySells.keys};

    final allKeysList = allKeys.toList();

    // Build a map of underlying symbols for option and future contracts
    // Option symbols look like "RELIANCE-2026-06-05-2500-CE"
    // Future symbols look like "RELIANCE JUN FUT" or "BTCUSDT"
    final underlyingKeyMap = <String, String>{}; // key -> underlying key
    final underlyingKeys = <String>{}; // unique underlying keys to fetch
    for (final key in allKeysList) {
      final parts = key.split('\x1F');
      final symbol = parts[0];
      final market = parts[1];
      final activeRow = activeHoldingsMap[key];
      final instType = activeRow?['instrument_type'] as String? ?? 'EQUITY';

      if (instType == 'OPTION' || instType == 'FUTURE') {
        final underlyingKey = '${foUnderlying(symbol)}\x1F$market';
        underlyingKeyMap[key] = underlyingKey;
        underlyingKeys.add(underlyingKey);
      }
    }

    // Fetch quotes for all keys: equity/crypto symbols + underlying symbols for derivatives
    final keysToFetch = <String>{...allKeysList, ...underlyingKeys}
        .where((k) {
          // Skip fetching derivative symbols directly — they won't resolve
          final instType = activeHoldingsMap[k]?['instrument_type'] as String? ?? 'EQUITY';
          if (instType == 'OPTION' || instType == 'FUTURE') return false;
          return true;
        })
        .toList();

    final batch = await MarketService.quotes([
      for (final key in keysToFetch)
        (symbol: key.split('\x1F')[0], market: key.split('\x1F')[1]),
    ]);
    await OptionVolService.ensure([
      for (final e in activeHoldingsMap.entries)
        if (e.value['instrument_type'] == 'OPTION') foUnderlying(e.key.split('\x1F')[0]),
    ]);
    final fetchedQuotes = [for (final key in keysToFetch) batch[key]];
    final quotesMap = <String, Quote?>{};
    for (int i = 0; i < keysToFetch.length; i++) {
      final key = keysToFetch[i];
      final q = fetchedQuotes[i];
      quotesMap[key] = q;
      if (q != null) {
        final parts = key.split('\x1F');
        final normSym = MarketService.normalizeSymbol(parts[0], parts[1]);
        quotesMap['$normSym\x1F${parts[1]}'] = q;
      }
    }

    for (final key in allKeysList) {
      final parts = key.split('\x1F');
      final symbol = parts[0];
      final market = parts[1];

      final activeRow = activeHoldingsMap[key];
      final quantity = (activeRow?['quantity'] as num?)?.toDouble() ?? 0.0;
      final avgPrice = (activeRow?['avg_price'] as num?)?.toDouble() ?? 0.0;
      final name = activeRow?['name'] as String? ?? symbolNames[key] ?? symbol;
      final instType = activeRow?['instrument_type'] as String? ?? 'EQUITY';
      // Cost basis in the instrument's own currency, for US positions. NULL on
      // INR markets, where avg_price is already native.
      final double? nativeAvgPrice =
          (activeRow?['native_avg_price'] as num?)?.toDouble();
      final String? nativeCurrency = activeRow?['native_currency'] as String?;
      double? nativeCurrentPrice;
      double? nativePreviousClose;

      double currentPrice;
      double previousClose;

      if (instType == 'OPTION' && underlyingKeyMap.containsKey(key)) {
        // For options: estimate current price from underlying spot price
        final underlyingKey = underlyingKeyMap[key]!;
        final uparts = underlyingKey.split('\x1F');
        final normUnderlyingKey = '${MarketService.normalizeSymbol(uparts[0], uparts[1])}\x1F${uparts[1]}';
        final underlyingQuote = quotesMap[underlyingKey] ?? quotesMap[normUnderlyingKey];
        
        final strikePrice = (activeRow?['strike_price'] as num?)?.toDouble() ?? 0.0;
        final optType = activeRow?['option_type'] as String? ?? 'CE';
        final expiryStr = activeRow?['expiry_date'] as String?;

        // Option positions decay against the VALUATION time, not the wall clock —
        // same fix as the futures branch below. Theta is the option equivalent of
        // cost of carry: with a live clock a closed market still bled premium every
        // hour, moving P&L with nothing trading.
        final daysLeft = MarketHours.daysToExpiry(
          expiryStr != null ? DateTime.tryParse(expiryStr) : null,
          market: market,
          fallback: 0.0,
        );
        double mark(double? spot, double days) => OptionPricing.positionMark(
              instrumentType: 'OPTION',
              optionType: optType,
              strike: strikePrice,
              spot: spot,
              daysToExpiry: days,
              entryPrice: avgPrice,
              underlying: uparts[0],
              expiry: DateTime.tryParse(expiryStr ?? ''),
            );
        currentPrice = mark(underlyingQuote?.price, daysLeft);
        previousClose = mark(underlyingQuote?.previousClose, math.max(0.0, daysLeft) + 1.0);

        // If created today, override previousClose with avgPrice
        final createdAtStr = activeRow?['created_at'] as String?;
        if (createdAtStr != null) {
          try {
            final createdAt = DateTime.parse(createdAtStr).toLocal();
            final now = DateTime.now();
            if (createdAt.year == now.year && createdAt.month == now.month && createdAt.day == now.day) {
              previousClose = avgPrice;
            }
          } catch (_) {}
        }
      } else if (instType == 'FUTURE' && underlyingKeyMap.containsKey(key)) {
        // For futures: derive price from underlying spot + carry cost
        final underlyingKey = underlyingKeyMap[key]!;
        final uparts = underlyingKey.split('\x1F');
        final normUnderlyingKey = '${MarketService.normalizeSymbol(uparts[0], uparts[1])}\x1F${uparts[1]}';
        final underlyingQuote = quotesMap[underlyingKey] ?? quotesMap[normUnderlyingKey];
        
        final spotPrice = underlyingQuote?.price ?? avgPrice;
        final spotPrevClose = underlyingQuote?.previousClose ?? spotPrice;
        final expiryStr = activeRow?['expiry_date'] as String?;

        // Calculate carry cost: futures ≈ spot × (1 + r × T)
        //
        // T comes from MarketHours.daysToExpiry, which values a closed market at
        // its last session close rather than at the live clock. THIS is the line
        // that made a short F&O position's P&L climb every hour through the
        // evening: carry shrinks as expiry approaches, so with a live clock the
        // futures price fell all night and a short gained about ₹4 an hour per
        // 2250-unit lot, with no trade and no price change behind it.
        double carryMultiplier = 1.0;
        if (expiryStr != null && expiryStr != 'PERPETUAL') {
          final daysLeft = MarketHours.daysToExpiry(
            DateTime.tryParse(expiryStr),
            market: market,
            fallback: 0.0,
          );
          if (daysLeft > 0) {
            // Risk-free rate ~6.5% annualized
            carryMultiplier = 1.0 + 0.065 * (daysLeft / 365.0);
          }
        }

        currentPrice = spotPrice * carryMultiplier;
        previousClose = spotPrevClose * carryMultiplier;

        // If created today, override previousClose with avgPrice
        final createdAtStr = activeRow?['created_at'] as String?;
        if (createdAtStr != null) {
          try {
            final createdAt = DateTime.parse(createdAtStr).toLocal();
            final now = DateTime.now();
            if (createdAt.year == now.year && createdAt.month == now.month && createdAt.day == now.day) {
              previousClose = avgPrice;
            }
          } catch (_) {}
        }
      } else if (market == MarketHours.usStock || market == MarketHours.commodity) {
        // A US quote is in USD but avg_price came from the engine in INR, so
        // every figure computed below would mix currencies. Convert the quote to
        // INR here and keep the USD pair aside for the dollar display.
        final normKey = '${MarketService.normalizeSymbol(symbol, market)}\x1F$market';
        final currentQuote = quotesMap[key] ?? quotesMap[normKey];
        nativeCurrentPrice = currentQuote?.price;
        nativePreviousClose = currentQuote?.previousClose ?? nativeCurrentPrice;
        final fx = currentQuote?.fxRate ?? CurrencyService.instance.usdInr;
        if (nativeCurrentPrice != null && fx != null && fx > 0) {
          currentPrice = nativeCurrentPrice * fx;
          previousClose = (nativePreviousClose ?? nativeCurrentPrice) * fx;
        } else {
          // No quote or no rate: show the position flat rather than off by ~88x.
          currentPrice = avgPrice;
          previousClose = avgPrice;
          nativeCurrentPrice ??= nativeAvgPrice;
          nativePreviousClose ??= nativeAvgPrice;
        }
      } else {
        // For stocks/crypto: use direct quote
        final normKey = '${MarketService.normalizeSymbol(symbol, market)}\x1F$market';
        final currentQuote = quotesMap[key] ?? quotesMap[normKey];
        currentPrice = currentQuote?.price ?? avgPrice;
        previousClose = currentQuote?.previousClose ?? currentPrice;
      }

      final totalBoughtToday = todayBuys[key] ?? 0.0;
      final cashInToday = todayBuyCost[key] ?? 0.0;
      final totalSoldToday = todaySells[key] ?? 0.0;
      final cashOutToday = todaySellCost[key] ?? 0.0;
      final realizedPnlToday = todayRealizedPnl[key] ?? 0.0;

      final invested = avgPrice * quantity.abs();
      final currentValue = currentPrice * quantity.abs();

      // Capital actually deployed. For F&O futures and SHORT options you only
      // block margin (~15% of notional), not the full contract value — so the
      // "invested" base must be the blocked margin. This makes the dashboard
      // reconcile with the portfolio screen: wallet + positions == total value.
      // (Long options already use premium paid = notional, so they're correct.)
      final double? marginBlocked =
          (activeRow?['margin_blocked'] as num?)?.toDouble();
      final bool foMarginBased =
          (instType == 'FUTURE' || (instType == 'OPTION' && quantity < 0)) &&
              marginBlocked != null &&
              marginBlocked > 0;
      final double capitalBase = foMarginBased ? marginBlocked : invested;

      double dayPnl = 0.0;
      double dayPnlPct = 0.0;

      if (quantity > 0) {
        double initialQty = quantity - totalBoughtToday + totalSoldToday;
        if (initialQty < 0) {
          initialQty = 0.0;
        }
        final initialValue = initialQty * previousClose;
        dayPnl = (currentValue + cashOutToday) - (initialValue + cashInToday);

        final double denominator = (initialQty * previousClose) + cashInToday;
        if (denominator > 0) {
          dayPnlPct = (dayPnl / denominator) * 100;
        }
      } else if (quantity < 0) {
        double initialQtyAbs =
            quantity.abs() - totalSoldToday + totalBoughtToday;
        if (initialQtyAbs < 0) {
          initialQtyAbs = 0.0;
        }
        final initialValue = initialQtyAbs * previousClose;
        dayPnl = (initialValue + cashOutToday) - (currentValue + cashInToday);

        final double denominator =
            (initialQtyAbs * previousClose) + cashOutToday;
        if (denominator > 0) {
          dayPnlPct = (dayPnl / denominator) * 100;
        }
      } else {
        dayPnl = realizedPnlToday;
        dayPnlPct = 0.0;
      }

      final bool hasActivityToday = totalBoughtToday > 0 || totalSoldToday > 0;
      if (!MarketHours.isOpen(market) && !hasActivityToday) {
        dayPnl = 0.0;
        dayPnlPct = 0.0;
      }

      final double pnl = quantity != 0.0
          ? (currentPrice - avgPrice) * quantity
          : realizedPnlToday;
      final double pnlPct = quantity != 0.0
          ? (capitalBase != 0 ? (pnl / capitalBase) * 100 : 0.0)
          : 0.0;

      results.add(
        Holding(
          symbol: symbol,
          name: name,
          market: market,
          quantity: quantity,
          avgPrice: avgPrice,
          currentPrice: currentPrice,
          previousClose: previousClose,
          invested: capitalBase,
          current: capitalBase + pnl,
          pnl: pnl,
          pnlPct: pnlPct,
          dayPnl: dayPnl,
          dayPnlPct: dayPnlPct,
          instrumentType: activeRow?['instrument_type'] as String? ?? 'EQUITY',
          optionType: activeRow?['option_type'] as String?,
          strikePrice: (activeRow?['strike_price'] as num?)?.toDouble(),
          expiryDate: activeRow?['expiry_date'] as String?,
          productType: activeRow?['product_type'] as String? ?? 'CNC',
          nativeAvgPrice: nativeAvgPrice,
          nativeCurrentPrice: nativeCurrentPrice,
          nativePreviousClose: nativePreviousClose,
          nativeCurrency: nativeCurrency,
        ),
      );
    }

    await _saveCache(
      'holdings_${user.id}',
      jsonEncode(results.map((e) => e.toJson()).toList()),
    );
    return results;
  }

  Future<List<Map<String, dynamic>>> getCachedWatchlistRaw() async {
    final user = currentUser;
    if (user == null) return [];
    final jsonStr = await _readCache('watchlist_raw_${user.id}');
    if (jsonStr == null) return [];
    try {
      final decoded = jsonDecode(jsonStr) as List;
      return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getWatchlistRaw() async {
    final user = currentUser;
    if (user == null) return [];
    DiagnosticsService.noteDbCall('watchlist.select');
    final rows = await client
        .from('watchlist')
        .select()
        .eq('user_id', user.id)
        .order('created_at', ascending: false);
    final results = (rows as List<dynamic>)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    await _saveCache('watchlist_raw_${user.id}', jsonEncode(results));
    return results;
  }

  Future<List<Quote>> getWatchlist() async {
    final user = currentUser;
    if (user == null) return [];

    final rows = await client
        .from('watchlist')
        .select()
        .eq('user_id', user.id)
        .order('created_at', ascending: false);
    final results = <Quote>[];

    final rowsList = (rows as List<dynamic>)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    // One batched price lookup (pushed prices, then a single cache query per
    // market) instead of a separate request per row.
    final batch = await MarketService.quotes([
      for (final row in rowsList)
        (
          symbol: row['symbol'] as String? ?? '',
          market: row['market'] as String? ?? 'stock',
        ),
    ]);
    final quotes = [
      for (final row in rowsList)
        batch['${row['symbol'] as String? ?? ''}\x1F${row['market'] as String? ?? 'stock'}'],
    ];

    for (int i = 0; i < rowsList.length; i++) {
      final row = rowsList[i];
      final symbol = row['symbol'] as String? ?? '';
      final market = row['market'] as String? ?? 'stock';
      final quote = quotes[i];

      if (quote != null) {
        results.add(quote);
      } else {
        results.add(
          Quote(
            symbol: symbol,
            yfSymbol: symbol,
            name: row['name'] as String? ?? symbol,
            price: 0.0,
            previousClose: 0.0,
            change: 0.0,
            changePct: 0.0,
            currency: 'INR',
            market: market,
          ),
        );
      }
    }
    await _saveCache(
      'watchlist_${user.id}',
      jsonEncode(results.map((e) => e.toJson()).toList()),
    );
    return results;
  }

  Future<List<Quote>> getMarketOverview() async {
    final overview = await MarketService.getMarketOverview();
    if (overview.isNotEmpty) {
      await _saveCache(
        'market_overview',
        jsonEncode(overview.map((e) => e.toJson()).toList()),
      );
    }
    return overview;
  }

  Future<Quote?> getQuote(String symbol, String market, {String? expiryDate}) async {
    final option = MarketService.parseDerivative(symbol);
    final isOption = option?.type == 'OPTION';
    final isFuture = symbol.contains(' FUT');

    if (market == 'stock' && (isOption || isFuture)) {
      final underlyingSymbol = isOption ? option!.underlying : symbol.split(' ')[0];
      if (isOption) await OptionVolService.ensure([underlyingSymbol]);
      final spotQuote = await MarketService.quote(underlyingSymbol, market);
      if (spotQuote == null) return null;

      double price = 0.0;
      double previousClose = 0.0;

      if (isFuture) {
        // Use the contract's ACTUAL days-to-expiry so the LTP matches the
        // portfolio screen and the fill engine (previously hardcoded 15 days,
        // which made the same future show a different price across screens).
        // Valued at the session close when the market is shut, NOT at the live
        // clock. Cost of carry shrinks as expiry approaches, so a live clock made
        // this price — and every F&O position's P&L — drift overnight, at weekends
        // and on holidays with nothing trading behind it.
        final daysToExpiry = MarketHours.daysToExpiry(
          expiryDate != null ? DateTime.tryParse(expiryDate) : null,
          fallback: 15.0,
        );
        price = OptionPricing.futurePrice(spot: spotQuote.price, daysToExpiry: daysToExpiry);
        previousClose = OptionPricing.futurePrice(spot: spotQuote.previousClose, daysToExpiry: daysToExpiry + 1.0);
      } else {
        // Option — priced with the shared Black-Scholes estimator so the LTP
        // matches the portfolio screen and the limit-fill engine exactly.
        final strikePrice = option!.strikePrice ?? 0.0;
        final optType = option.optionType ?? 'CE';
        final expiry = DateTime.tryParse(option.expiryDate ?? '');

        // Same reason as the futures branch above: theta decays against the
        // valuation time, not the wall clock, so a closed market holds its premium.
        final daysToExpiry = MarketHours.daysToExpiry(expiry);

        double mark(double spot, double days) => OptionPricing.positionMark(
              instrumentType: 'OPTION',
              optionType: optType,
              strike: strikePrice,
              spot: spot,
              daysToExpiry: days,
              entryPrice: 0,
              underlying: underlyingSymbol,
              expiry: expiry,
            );
        price = mark(spotQuote.price, daysToExpiry);
        previousClose = mark(spotQuote.previousClose, daysToExpiry + 1.0);
      }

      final change = price - previousClose;
      final changePct = previousClose > 0 ? (change / previousClose) * 100 : 0.0;

      return Quote(
        symbol: symbol,
        yfSymbol: symbol,
        name: symbol,
        price: price,
        previousClose: previousClose,
        change: change,
        changePct: changePct,
        currency: 'INR',
        market: 'stock',
      );
    }

    return await MarketService.quote(symbol, market);
  }

  /// Builds an option chain from REAL NSE strikes (the `instruments` table),
  /// priced with the same Black-Scholes estimator the fill engine + portfolio
  /// use — so the chain price always matches the fill/position price. Returns
  /// null when no F&O instruments exist for the symbol (caller then falls back
  /// to the live providers / mock chain).
  Future<Map<String, dynamic>?> getOptionChainFromDb(
    String symbol, {
    String market = 'stock',
    int strikeCount = 25,
  }) async {
    if (market != 'stock') return null;

    final clean =
        symbol.toUpperCase().trim().replaceAll('.NS', '').replaceAll('.BO', '');
    String und = clean;
    if (clean == '^NSEI' || clean == 'NIFTY' || clean == 'NIFTY50' || clean == 'NIFTY 50') {
      und = 'NIFTY';
    } else if (clean == '^NSEBANK' || clean == 'BANKNIFTY' || clean == 'BANK NIFTY') {
      und = 'BANKNIFTY';
    } else if (clean == '^BSESN' || clean == 'SENSEX') {
      und = 'SENSEX';
    }

    final spotQuote = await MarketService.quote(symbol, market);
    if (spotQuote == null || spotQuote.price <= 0) return null;
    final double spot = spotQuote.price;
    final double prevClose =
        spotQuote.previousClose > 0 ? spotQuote.previousClose : spot;

    List<dynamic> rows;
    try {
      // Prefer REAL open interest + EOD close from the daily NSE bhavcopy.
      final q = await client.rpc('get_option_chain_quotes', params: {
        'p_underlying': und,
        'p_spot': spot,
        'p_strike_count': strikeCount,
      });
      rows = (q as List<dynamic>?) ?? [];
      if (rows.isEmpty) {
        // Fallback: real strikes from the instruments table (no OI/close).
        final s = await client.rpc('get_option_chain_strikes', params: {
          'p_underlying': und,
          'p_spot': spot,
          'p_strike_count': strikeCount,
        });
        rows = (s as List<dynamic>?) ?? [];
      }
    } catch (e) {
      debugPrint('getOptionChainFromDb RPC failed: $e');
      return null;
    }
    if (rows.isEmpty) return null;
    await OptionVolService.ensure([und]);

    final Map<String, List<Map<String, dynamic>>> byExpiry = {};
    for (final r in rows) {
      final m = Map<String, dynamic>.from(r as Map);
      final ed = m['expiry_date'].toString();
      (byExpiry[ed] ??= []).add(m);
    }

    final now = DateTime.now();
    final chains = <Map<String, dynamic>>[];
    for (final entry in byExpiry.entries) {
      final expiry = entry.key;
      final expDate = DateTime.tryParse(expiry) ?? now;
      // Chain premiums hold still outside market hours too, so the chain a user
      // reads in the evening matches the one they saw at the close.
      final daysLeft = MarketHours.daysToExpiry(expDate);
      final strikes = <Map<String, dynamic>>[];
      for (final row in entry.value) {
        final strike = (row['strike_price'] as num).toDouble();
        strikes.add({
          'strike_price': strike,
          'call': _buildDbOption(clean, expiry, strike, 'CE', spot, prevClose, daysLeft,
              realOi: row['ce_oi'] as num?, realClose: row['ce_close'] as num?),
          'put': _buildDbOption(clean, expiry, strike, 'PE', spot, prevClose, daysLeft,
              realOi: row['pe_oi'] as num?, realClose: row['pe_close'] as num?),
        });
      }
      chains.add({
        'expiry_date': expiry,
        'days_to_expiry': daysLeft.ceil().clamp(0, 100000),
        'strikes': strikes,
      });
    }
    if (chains.isEmpty) return null;

    final result = <String, dynamic>{
      'underlying': clean,
      'spot_price': spot,
      'change': spotQuote.change,
      'change_pct': spotQuote.changePct,
      'expiries': chains.map((c) => c['expiry_date']).toList(),
      'chains': chains,
      'futures': _buildDbFutures(clean, spot, spotQuote.change, spotQuote.changePct),
      'derivative_type': 'options',
      'source': 'nse_db',
    };
    // Normalize to plain JSON types (List<dynamic>/Map<String,dynamic>) so the
    // UI's firstWhere(orElse: () => null) and `as List<dynamic>` casts behave
    // exactly as they do for the provider/mock chain. Avoids reified-generic
    // type errors from the strongly-typed maps built above.
    return jsonDecode(jsonEncode(result)) as Map<String, dynamic>;
  }

  Map<String, dynamic> _buildDbOption(
    String clean, String expiry, double strike, String optType,
    double spot, double prevClose, double daysToExpiry,
    {num? realOi, num? realClose}
  ) {
    final expiryDay = DateTime.tryParse(expiry);
    // Same Black-Scholes model as the fill engine (execute-pending-orders) and
    // Portfolio, so the chain shows the price an order actually fills at. The
    // real NSE close is kept as `nse_close` for the strike detail; it is not
    // used for pricing because the bhavcopy can be days old and untraded
    // contracts carry placeholder closes (e.g. a ₹1,495 OTM put with OI 0).
    final price = OptionPricing.optionPremium(
      optionType: optType, spot: spot, strike: strike, daysToExpiry: daysToExpiry, symbol: clean, expiry: expiryDay);
    final prev = OptionPricing.optionPremium(
      optionType: optType, spot: prevClose, strike: strike, daysToExpiry: daysToExpiry + 1.0, symbol: clean, expiry: expiryDay);
    final change = price - prev;
    final changePct = prev > 0 ? (change / prev) * 100.0 : 0.0;
    // Open interest: use the REAL value from the NSE bhavcopy when available
    // (so PCR / Max-Pain / OI bars are genuine market data). Only fall back to
    // a deterministic, ATM-peaked estimate when no real OI exists for a strike.
    final int oi;
    if (realOi != null) {
      oi = realOi.round();
    } else {
      final moneyness = spot > 0 ? (strike - spot) / (0.06 * spot) : 0.0;
      oi = (60000 * math.exp(-(moneyness * moneyness))).round();
    }
    final strikeLabel =
        strike == strike.roundToDouble() ? strike.toInt().toString() : strike.toString();
    return {
      'symbol': '$clean-$expiry-$strikeLabel-$optType',
      'provider_symbol': '$clean-$expiry-$strikeLabel-$optType',
      'underlying': clean,
      'strike_price': strike,
      'expiry_date': expiry,
      'option_type': optType,
      'name': '$clean $expiry $strikeLabel $optType',
      'price': price,
      'previous_close': prev,
      // Real NSE end-of-day close for this contract (null if not in bhavcopy).
      'nse_close': realClose,
      'change': change,
      'change_pct': changePct,
      'open_interest': oi,
      'implied_volatility': (OptionPricing.contractVol(clean, expiryDay, strike) ?? OptionPricing.sigmaFor(clean)) * 100,
      'volume': (oi * 0.4).round(),
      'bid': (price * 0.98 * 100).round() / 100,
      'ask': (price * 1.02 * 100).round() / 100,
      'source': realOi != null ? 'nse_bhavcopy' : 'nse_db',
    };
  }

  List<Map<String, dynamic>> _buildDbFutures(
    String clean, double spot, double change, double changePct,
  ) {
    const months = ['JAN','FEB','MAR','APR','MAY','JUN','JUL','AUG','SEP','OCT','NOV','DEC'];
    final now = DateTime.now();
    final futures = <Map<String, dynamic>>[];
    int monthOffset = 0;
    while (futures.length < 3 && monthOffset < 6) {
      final d = DateTime(now.year, now.month + monthOffset, 1);
      final lastDay = DateTime(d.year, d.month + 1, 0);
      var diff = lastDay.weekday - DateTime.thursday;
      if (diff < 0) diff += 7;
      final lastThu = lastDay.subtract(Duration(days: diff));
      final expiryDt = DateTime(lastThu.year, lastThu.month, lastThu.day, 15, 30);
      monthOffset++;
      if (expiryDt.isBefore(now)) continue;
      final daysLeft = MarketHours.daysToExpiry(expiryDt);
      final fut = OptionPricing.futurePrice(spot: spot, daysToExpiry: daysLeft);
      final futRounded = (fut * 100).round() / 100;
      final futChange = (change * (spot > 0 ? fut / spot : 1.0) * 100).round() / 100;
      final expiryStr =
          '${lastThu.year}-${lastThu.month.toString().padLeft(2, '0')}-${lastThu.day.toString().padLeft(2, '0')}';
      futures.add({
        'symbol': '$clean ${months[lastThu.month - 1]} FUT',
        'name': 'NSE FUTURES · $expiryStr',
        'price': futRounded,
        'previous_close': ((futRounded - futChange) * 100).round() / 100,
        'change': futChange,
        'change_pct': changePct,
        'expiry_date': expiryStr,
        'currency': 'INR',
        'source': 'nse_db',
        'low': (futRounded * 0.985 * 100).round() / 100,
        'high': (futRounded * 1.015 * 100).round() / 100,
        'volume': 150000,
      });
    }
    return futures;
  }

  /// The Weekly League from `league_board()` (20261105000000_weekly_league.sql):
  /// ranked by realised return %, at least 2 closing trades to rank. [scope] is
  /// 'week', 'all' or 'friends'. Rows are rank order with the caller's own row
  /// always present (rank null when not yet qualified), each with its plan tier.
  Future<List<Map<String, dynamic>>> getLeagueBoard(String scope, {int limit = 50}) async {
    final data = await client.rpc('league_board', params: {'p_scope': scope, 'p_limit': limit});
    final rows = [for (final e in data as List<dynamic>) Map<String, dynamic>.from(e as Map)];
    // Plan badges from user_tiers in one follow-up query; profiles.plan is never written.
    final tiers = await _tiersFor(rows.map((r) => r['user_id'] as String?).whereType<String>().toList());
    for (final r in rows) {
      r['tier'] = tiers[r['user_id']] ?? 'free';
    }
    return rows;
  }

  /// Tier per user id, for a set of users.
  ///
  /// Never throws: a leaderboard that fails to load because a decorative badge
  /// could not be fetched would be a bad trade. On failure everyone reads as
  /// free, which shows no badge at all.
  Future<Map<String, String>> _tiersFor(List<String> userIds) async {
    if (userIds.isEmpty) return {};
    try {
      DiagnosticsService.noteDbCall('user_tiers.select');
      final data = await client
          .from('user_tiers')
          .select('user_id, tier')
          .inFilter('user_id', userIds);
      final map = <String, String>{};
      for (final row in data as List<dynamic>) {
        final r = Map<String, dynamic>.from(row as Map);
        final id = r['user_id'] as String?;
        final tier = r['tier'] as String?;
        if (id != null && tier != null) map[id] = tier;
      }
      return map;
    } catch (e) {
      debugPrint('getLeagueBoard: tier lookup failed, showing no badges: $e');
      return {};
    }
  }

  /// Everything currently on sale, cheapest first. The database is the only
  /// place prices are written down.
  Future<List<PlanOption>> getPlanCatalogue() async {
    DiagnosticsService.noteDbCall('plan_catalogue.select');
    final data = await client
        .from('plan_catalogue')
        .select()
        .eq('is_active', true)
        .order('sort_order');
    return (data as List<dynamic>)
        .map((e) => PlanOption.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Opens a checkout for [sku] and returns the Razorpay-hosted page to send the
  /// user to.
  ///
  /// `mode: 'hosted'` is what removes the second sign-in. The app used to deep
  /// link to the web app's plans page, where the user had to authenticate all over
  /// again before they could pay. Now the server creates the Razorpay order or
  /// subscription and returns a URL for the standalone checkout page at
  /// `/app/pay`, which runs Razorpay in the browser with no login. The URL carries
  /// only opaque provider ids — no session, token or user id ever goes into it.
  ///
  /// Currency and price are decided server-side from `profiles.location` and
  /// `plan_catalogue`. Nothing here can influence either — the SKU is the whole
  /// request.
  ///
  /// Throws with the server's own message for the cases a user needs to read:
  /// already subscribed, checkout already in progress, plan withdrawn, too many
  /// attempts.
  Future<String> startHostedCheckout(String sku, {String? contact}) async {
    final session = await createPaymentSession(sku, contact: contact);
    final url = session.hostedUrl;
    if (url == null || !url.startsWith('https://')) {
      throw Exception('We could not start the payment. Please try again.');
    }
    return url;
  }

  /// Creates a Razorpay Order / Subscription server-side and returns the
  /// [PaymentSession] needed by native `razorpay_flutter` (along with the
  /// hosted `/app/pay` fallback URL and prefill metadata).
  Future<PaymentSession> createPaymentSession(
    String sku, {
    String? contact,
  }) async {
    DiagnosticsService.noteDbCall('create-payment-order');
    final payload = <String, dynamic>{
      'sku': sku,
      'mode': 'hosted',
      if (contact != null && contact.trim().isNotEmpty)
        'contact': contact.trim(),
    };
    final data = await _invokeOrderFunction(
      'create-payment-order',
      payload,
      fallbackError: 'We could not start the payment. Please try again.',
    );
    final session = PaymentSession.fromJson(sku, data);
    if (session.keyId.isEmpty ||
        (session.orderId == null && session.subscriptionId == null)) {
      throw Exception('We could not start the payment. Please try again.');
    }
    return session;
  }

  /// Where the checkout remembers the mobile number on this phone.
  static const phonePrefKey = 'tt_checkout_phone_v1';

  /// Reads the user's saved mobile number: the one from Edit profile
  /// (`profiles.phone`), else the one an older app version kept in `auth.users`.
  Future<String?> getSavedPhoneNumber() async {
    final user = currentUser;
    if (user == null) return null;
    try {
      final row = await client
          .from('profiles')
          .select('phone')
          .eq('id', user.id)
          .maybeSingle();
      final dbPhone = (row?['phone'] as String?)?.trim();
      if (dbPhone != null && dbPhone.isNotEmpty) return dbPhone;
    } catch (_) {}
    final metaPhone = (user.userMetadata?['phone'] as String?)?.trim();
    return metaPhone == null || metaPhone.isEmpty ? null : metaPhone;
  }

  /// Polls `payment_orders` / `subscriptions` until `razorpay-webhook` has
  /// verified the payment signature and credited the user's wallet or tier.
  Future<bool> waitForPaymentGrant(
    PaymentSession session, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      try {
        if (await isPaymentGranted(session)) return true;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 1500));
    }
    return false;
  }

  /// Whether `razorpay-webhook` has credited [session]. Throws when the server
  /// cannot be reached, so "offline" is never mistaken for "not paid".
  Future<bool> isPaymentGranted(PaymentSession session) async {
    if (session.kind == 'subscription') {
      final subId = session.subscriptionId ?? session.orderId;
      if (subId != null) {
        final row = await client
            .from('subscriptions')
            .select('status')
            .eq('provider_subscription_id', subId)
            .maybeSingle();
        if (row?['status'] == 'active') return true;
      }
    }
    if (session.orderId == null) return false;
    final row = await client
        .from('payment_orders')
        .select('status, credited_at')
        .eq('provider_order_id', session.orderId!)
        .maybeSingle();
    return row?['credited_at'] != null || row?['status'] == 'paid';
  }

  Future<Map<String, dynamic>> getAutopsy() async {
    final user = currentUser;
    if (user == null) {
      return {'summary': 'Sign in to see autopsy insights.', 'insights': []};
    }

    try {
      final response = await client.functions.invoke('trade-autopsy');
      final rawData = response.data;
      if (rawData is Map) {
        return Map<String, dynamic>.from(rawData);
      } else if (rawData is String) {
        return jsonDecode(rawData) as Map<String, dynamic>;
      }
    } catch (e) {
      // Fallback
      return {
        'summary': 'Failed to load live autopsy insights. Please try again.',
        'insights': [],
      };
    }

    return {'summary': 'Failed to parse autopsy insights.', 'insights': []};
  }

  Future<void> addToWatchlist(
    String symbol,
    String market, [
    String? name,
  ]) async {
    final user = currentUser;
    if (user == null) return;
    await client.from('watchlist').upsert({
      'user_id': user.id,
      'symbol': symbol,
      'market': market,
      'name': name,
    }, onConflict: 'user_id,symbol,market');
  }

  Future<bool> isWatched(String symbol, String market) async {
    final user = currentUser;
    if (user == null) return false;
    final rows = await client
        .from('watchlist')
        .select('id')
        .eq('user_id', user.id)
        .eq('symbol', symbol)
        .eq('market', market);
    return (rows as List).isNotEmpty;
  }

  Future<void> removeFromWatchlist(String symbol, String market) async {
    final user = currentUser;
    if (user == null) return;
    await client
        .from('watchlist')
        .delete()
        .eq('user_id', user.id)
        .eq('symbol', symbol)
        .eq('market', market);
  }

  /// The user's watchlists, first one first. Creates "My Watchlist" when there
  /// are none, so a user always has a first list to hold stocks starred without
  /// one (`watchlist_id` null). See 20261103020000_multiple_watchlists.sql.
  Future<List<Map<String, dynamic>>> getWatchlists() async {
    final user = currentUser;
    if (user == null) return [];
    List<Map<String, dynamic>> read(dynamic rows) =>
        (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    var lists = read(await client
        .from('watchlists')
        .select()
        .eq('user_id', user.id)
        // ascending is not the default in postgrest-dart. The first list must
        // stay first: it is where stocks starred without a list go.
        .order('sort_order', ascending: true)
        .order('created_at', ascending: true));
    if (lists.isEmpty) {
      lists = read(await client
          .from('watchlists')
          .insert({'user_id': user.id, 'name': 'My Watchlist'})
          .select());
    }
    return lists;
  }

  Future<void> saveWatchlist({String? id, required String name, required String color}) async {
    final user = currentUser;
    if (user == null) return;
    if (id == null) {
      await client.from('watchlists').insert({
        'user_id': user.id,
        'name': name,
        'color': color,
        'sort_order': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      });
    } else {
      await client.from('watchlists').update({'name': name, 'color': color}).eq('id', id);
    }
  }

  /// Deletes a list and every stock in it.
  Future<void> deleteWatchlist(String id) =>
      client.from('watchlists').delete().eq('id', id);

  /// Moves a watched stock to another list and/or section. Pass [section] as an
  /// empty string to take it out of any section.
  Future<void> updateWatchlistItem(String itemId, {String? watchlistId, String? section}) {
    return client.from('watchlist').update({
      'watchlist_id': ?watchlistId,
      if (section != null) 'section': section.trim().isEmpty ? null : section.trim(),
    }).eq('id', itemId);
  }

  // ── Price Alerts ──────────────────────────────────────────────────────────

  /// Creates a price alert. [direction] is 'above' or 'below'. The reference
  /// price (current price at creation) is stored for context.
  Future<PriceAlert?> createPriceAlert({
    required String symbol,
    required String market,
    String? name,
    required double targetPrice,
    required String direction,
    double? referencePrice,
  }) async {
    final user = currentUser;
    if (user == null) return null;
    final row = await client
        .from('price_alerts')
        .insert({
          'user_id': user.id,
          'symbol': symbol,
          'market': market,
          'name': name,
          'target_price': targetPrice,
          'direction': direction,
          'reference_price': referencePrice,
          'status': 'active',
        })
        .select()
        .maybeSingle();
    if (row == null) return null;
    return PriceAlert.fromJson(Map<String, dynamic>.from(row as Map));
  }

  /// Returns the user's price alerts, newest first. When [symbol] is provided,
  /// only alerts for that symbol are returned. When [activeOnly] is true, only
  /// alerts with status 'active' are returned.
  Future<List<PriceAlert>> getPriceAlerts({
    String? symbol,
    String? market,
    bool activeOnly = false,
  }) async {
    final user = currentUser;
    if (user == null) return [];
    try {
      DiagnosticsService.noteDbCall('price_alerts.select');
      var query = client.from('price_alerts').select().eq('user_id', user.id);
      if (symbol != null) query = query.eq('symbol', symbol);
      if (market != null) query = query.eq('market', market);
      if (activeOnly) query = query.eq('status', 'active');
      final data = await query.order('created_at', ascending: false);
      return (data as List<dynamic>)
          .map((e) => PriceAlert.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      if (FirebaseService.isTransientNetworkError(e)) return [];
      rethrow;
    }
  }

  /// Permanently deletes a price alert.
  Future<void> deletePriceAlert(String id) async {
    final user = currentUser;
    if (user == null) return;
    await client
        .from('price_alerts')
        .delete()
        .eq('id', id)
        .eq('user_id', user.id);
  }

  /// Evaluates all active price alerts against the latest quotes. When a
  /// target is crossed, writes one `notifications` row — which reaches the phone
  /// tray via the push trigger — and marks the alert 'triggered'. Safe to call on
  /// every refresh cycle: it returns early when the user has no active alerts
  /// and never throws on network errors.
  Future<void> evaluatePriceAlerts() async {
    final user = currentUser;
    if (user == null) return;
    try {
      final alerts = await getPriceAlerts(activeOnly: true);
      if (alerts.isEmpty) return;

      // Fetch one quote per unique (symbol, market) pair.
      final uniqueKeys = <String, PriceAlert>{};
      for (final a in alerts) {
        uniqueKeys['${a.symbol}\x1F${a.market}'] = a;
      }
      final priceBySymbol = <String, double>{};
      final fetched = await MarketService.quotes(
        uniqueKeys.values
            .map((a) => (symbol: a.symbol, market: a.market))
            .toList(),
      );
      fetched.forEach((key, q) {
        if (q.price > 0) priceBySymbol[key] = q.price;
      });

      for (final alert in alerts) {
        final price = priceBySymbol['${alert.symbol}\x1F${alert.market}'];
        if (price == null) continue;

        final crossed = alert.isAbove
            ? price >= alert.targetPrice
            : price <= alert.targetPrice;
        if (!crossed) continue;

        // Mark triggered first (atomic guard): only proceed if THIS call wins
        // the active->triggered transition, so the notification fires once.
        final claim = await client
            .from('price_alerts')
            .update({
              'status': 'triggered',
              'triggered_at': DateTime.now().toUtc().toIso8601String(),
            })
            .eq('id', alert.id)
            .eq('status', 'active')
            .select();
        if ((claim as List).isEmpty) continue;

        final displaySymbol = (alert.name?.isNotEmpty ?? false)
            ? alert.name!
            : alert.symbol.replaceFirst('NSE:', '');
        final title = 'Price Alert: $displaySymbol';
        final body =
            '$displaySymbol is now ₹${price.toStringAsFixed(2)} '
            '(${alert.isAbove ? 'above' : 'below'} your target of ₹${alert.targetPrice.toStringAsFixed(2)}).';

        // This insert is the ONLY notification needed: the row appears in the
        // notifications screen, and trg_push_on_notification pushes it to the
        // tray via FCM on the 'price_alert' channel (so it keeps its dedicated
        // sound). A local push used to be posted here as well, which delivered
        // every triggered alert twice — the same duplicate the order path had.
        // The server-side evaluate-price-alerts cron already relies on this row
        // alone, so both paths now behave identically.
        try {
          await client.from('notifications').insert({
            'user_id': user.id,
            'title': title,
            'body': body,
            'is_read': false,
            'action_type': 'price_alert',
            'action_data': {'symbol': alert.symbol, 'market': alert.market},
          });
        } catch (_) {}
      }
    } catch (e) {
      if (FirebaseService.isTransientNetworkError(e)) return;
      debugPrint('evaluatePriceAlerts error: $e');
    }
  }

  // Step 2 of the server-trust migration. When true, order placement is routed
  // through the validated server-side 'place-order' edge function (the trusted
  // "teller"): the server authenticates the user from their JWT, validates every
  // field, fetches a trusted price, and runs all money math via the audited
  // execution engine — the phone never computes balances or writes money rows.
  // Flip this to false to instantly revert to the legacy on-device path
  // (_placeOrderLocal) without any other code change. The legacy path still
  // works because direct table writes are not locked down until Step 3.
  static const bool _useServerPlaceOrder = true;

  // Step 3: when true, the phone performs NO direct money-table writes — order
  // execution and expiry settlement run entirely on the server (place-order
  // triggers execution on placement; crons also run on schedule). This MUST
  // stay true once the database write-lockdown (RLS) is applied.
  // ignore: prefer_final_fields
  static bool _serverExecOnly = true;

  Future<Order> placeOrder({
    required String symbol,
    required String market,
    required String side,
    required double quantity,
    double? price,
    bool isMarket = true,
    String instrumentType = 'EQUITY',
    double? strikePrice,
    String? optionType,
    String? expiryDate,
    bool isIntraday = false,
    bool isExitOrder = false,
    double? amount,
    double? triggerPrice,
    String? clientOrderId,
  }) async {
    if (!_useServerPlaceOrder) {
      return _placeOrderLocal(
        symbol: symbol,
        market: market,
        side: side,
        quantity: quantity,
        price: price,
        isMarket: isMarket,
        instrumentType: instrumentType,
        strikePrice: strikePrice,
        optionType: optionType,
        expiryDate: expiryDate,
        isIntraday: isIntraday,
        isExitOrder: isExitOrder,
      );
    }

    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');

    final body = <String, dynamic>{
      'symbol': symbol,
      'market': market,
      'side': side.toLowerCase(),
      'quantity': quantity,
      'isMarket': isMarket,
      'instrumentType': instrumentType,
      'isExitOrder': isExitOrder,
      'amount': ?amount,
      'triggerPrice': ?triggerPrice,
      'clientOrderId': ?clientOrderId,
      'price': ?price,
      'strikePrice': ?strikePrice,
      'optionType': ?optionType,
      'expiryDate': ?expiryDate,
    };

    Map<String, dynamic> data;
    try {
      final response = await client.functions.invoke('place-order', body: body);
      final raw = response.data;
      if (raw is Map) {
        data = Map<String, dynamic>.from(raw);
      } else if (raw is String && raw.isNotEmpty) {
        data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } else {
        throw Exception('Order service returned an empty response');
      }
    } on FunctionException catch (e) {
      // Surface the server's validation/auth error message to the UI.
      final details = e.details;
      Map? detailMap;
      try {
        detailMap = details is Map ? details : (details is String && details.startsWith('{') ? jsonDecode(details) as Map? : null);
      } catch (_) {}
      if (detailMap != null && detailMap['code'] == 'plan_limit') {
        throw PlanLimitException(
          '${detailMap['feature'] ?? PlanFeature.foTrades}',
          '${detailMap['error'] ?? 'Plan limit reached.'}',
          limit: (detailMap['limit'] as num?)?.toInt(),
        );
      }
      String msg = 'Order failed. Please try again.';
      if (details is Map && details['error'] != null) {
        msg = details['error'].toString();
      } else if (details is String && details.isNotEmpty) {
        try {
          final parsed = jsonDecode(details);
          if (parsed is Map && parsed['error'] != null) {
            msg = parsed['error'].toString();
          } else {
            msg = details;
          }
        } catch (_) {
          msg = details;
        }
      }
      throw Exception(msg);
    }

    if (data['error'] != null) {
      throw Exception(data['error'].toString());
    }

    final orderId = data['order_id'] as String?;
    final status = data['status'] as String? ?? 'pending';

    // Fetch the resulting order row to return to the UI. For executed F&O orders
    // the pending row is replaced by a fresh executed order, so fall back to the
    // most recent order for this symbol when the original id is gone.
    Map<String, dynamic>? row;
    if (orderId != null) {
      final byId =
          await client.from('orders').select().eq('id', orderId).maybeSingle();
      if (byId != null) row = Map<String, dynamic>.from(byId as Map);
    }
    if (row == null) {
      final latest = await client
          .from('orders')
          .select()
          .eq('user_id', user.id)
          .eq('symbol', symbol)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      if (latest != null) row = Map<String, dynamic>.from(latest as Map);
    }

    if (row != null) {
      return Order.fromJson(row);
    }

    // Last-resort synthetic order so the UI can still react to the status.
    return Order(
      id: orderId ?? '',
      symbol: symbol,
      name: symbol,
      market: market,
      side: side.toLowerCase(),
      quantity: quantity,
      price: price ?? 0.0,
      total: (price ?? 0.0) * quantity,
      status: status,
    );
  }

  Future<Order> _placeOrderLocal({
    required String symbol,
    required String market,
    required String side,
    required double quantity,
    double? price,
    bool isMarket = true,
    String instrumentType = 'EQUITY',
    double? strikePrice,
    String? optionType,
    String? expiryDate,
    bool isIntraday = false,
    bool isExitOrder = false,
  }) async {
    side = side.toLowerCase();
    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');

    final profile = await getUserProfile();
    if (profile == null) throw Exception('Profile not found');

    double limitPrice = price ?? 0.0;
    double currentPrice = 0.0;
    String name = symbol;
    bool isQuoteAvailable = false;
    String priceSource = 'FALLBACK_PREFILLED';
    final nseContractDate = DateTime.now().toIso8601String().split('T')[0];

    if (instrumentType == 'EQUITY') {
      final quote = await MarketService.quote(symbol, market);
      if (quote != null && quote.price > 0) {
        currentPrice = quote.price;
        name = quote.name;
        isQuoteAvailable = true;
        priceSource = 'EQUITY_LTP';
      } else {
        if (price == null || price <= 0) {
          throw Exception('Market quote unavailable');
        }
        currentPrice = price;
      }
    } else if (instrumentType == 'OPTION') {
      // The market-quote endpoint returns the UNDERLYING spot price for an
      // option contract symbol (e.g. ~1330 for a RELIANCE option), NOT the
      // option premium. The client computes and displays the correct premium
      // (via the option chain) and passes it as `price`. Use that premium as
      // the execution price so the cost charged matches what the user saw and
      // confirmed. Without this, an option buy is wrongly priced at the
      // underlying's price and gets rejected for "insufficient balance".
      if (price != null && price > 0) {
        currentPrice = price;
        isQuoteAvailable = true;
        priceSource = 'OPTION_PREMIUM';
        name = '$symbol $expiryDate $strikePrice $optionType';
      } else {
        final liveQuote = await MarketService.quote(symbol, market);
        if (liveQuote != null && liveQuote.price > 0) {
          currentPrice = liveQuote.price;
          name = liveQuote.name;
          isQuoteAvailable = true;
          priceSource = 'OPTION_PREMIUM';
        } else {
          throw Exception('Live derivative quote unavailable. Please try again.');
        }
      }
    } else {
      // FUTURE: the underlying-tracked quote is an acceptable proxy for the
      // futures price; fall back to the client-supplied price if unavailable.
      final liveQuote = await MarketService.quote(symbol, market);
      if (liveQuote != null && liveQuote.price > 0) {
        currentPrice = liveQuote.price;
        name = liveQuote.name;
        isQuoteAvailable = true;
        priceSource = 'FUTURE_LTP';
      } else {
        if (price == null || price <= 0) {
          throw Exception('Live derivative quote unavailable. Please try again.');
        }
        currentPrice = price;
        name = '$symbol Perpetual Futures';
      }
    }

    // Critical guard: never allow orders at price 0
    if (currentPrice <= 0) {
      throw Exception('Cannot place order: price is ₹0. Quote may be temporarily unavailable.');
    }

    bool executeImmediately = isMarket;
    if (!isMarket) {
      if (isQuoteAvailable) {
        if (side == 'buy') {
          executeImmediately = (currentPrice <= limitPrice);
        } else {
          executeImmediately = (currentPrice >= limitPrice);
        }
      } else {
        executeImmediately = false;
      }
    }

    // Market-hours gate for ALL markets (equity, F&O, crypto). Previously this
    // only applied to non-stock markets, so equity and F&O orders (which use
    // market == 'stock') executed at any hour. Now any order placed while its
    // market is closed is routed to pending and the pending executor (which
    // also respects market hours) fills it once the market reopens. Crypto is
    // unaffected since MarketHours.isOpen('crypto') is always true.
    if (!MarketHours.isOpen(market)) {
      executeImmediately = false;
    }

    // Option limit orders must WAIT for the live premium to reach the limit.
    // For options, currentPrice above is the client-supplied premium (which
    // equals the limit the user typed), so the buy/sell comparison would always
    // be satisfied and fill instantly. Route option limit orders to the pending
    // executor instead — it evaluates the trigger against a live computed
    // premium (intrinsic + time value) and only fills once the limit is hit.
    if (instrumentType == 'OPTION' && !isMarket) {
      executeImmediately = false;
    }

    if (!executeImmediately) {
      final targetPrice = isMarket ? currentPrice : limitPrice;
      final total = targetPrice * quantity;

      final order = await client
          .from('orders')
          .insert({
            'user_id': user.id,
            'symbol': symbol,
            'name': name,
            'market': market,
            'side': side,
            'quantity': quantity,
            'price': targetPrice,
            // Mirrors place-order: `price` is overwritten with the fill price at
            // execution, so the requested trigger only survives here. Required
            // by orders_pending_limit_has_trigger for a resting limit order.
            'limit_price': isMarket ? null : limitPrice,
            'total': total,
            'realized_pnl': 0.0,
            'status': 'pending',
            'order_type': isMarket ? 'market' : 'limit',
            'instrument_type': instrumentType,
            'strike_price': strikePrice,
            'option_type': optionType,
            'expiry_date': expiryDate,
            'execution_price_source': priceSource,
            'execution_reference_price': currentPrice,
            'nse_contract_date': nseContractDate,
            'is_exit': isExitOrder,
          })
          .select()
          .maybeSingle();

      if (order == null) throw Exception('Could not place order');

      try {
        await client.from('notifications').insert({
          'user_id': user.id,
          'title': 'Order Pending',
          'body':
              '${side.toUpperCase()} ${quantity.toStringAsFixed(market == "crypto" ? 4 : 0)} $symbol placed at ₹${targetPrice.toStringAsFixed(2)}',
          'is_read': false,
          'action_type': 'order',
          'action_data': {'symbol': symbol, 'market': market},
        });
      } catch (_) {}

      return Order.fromJson(Map<String, dynamic>.from(order as Map));
    }

    final execPrice = currentPrice;
    final total = execPrice * quantity;

    if (_activeChargeConfig == null) {
      await fetchActiveChargeConfig();
    }

    final Map<String, double> charges = (market == 'stock')
        ? calculateTransactionCharges(
            instrumentType: instrumentType,
            side: side,
            quantity: quantity,
            price: execPrice,
            isIntraday: isIntraday,
          )
        : {
            'brokerage': 0.0,
            'stamp_duty': 0.0,
            'tax_charges': 0.0,
            'total_charges': 0.0,
          };
    final totalCharges = charges['total_charges'] ?? 0.0;

    final bool isDerivative = instrumentType == 'FUTURE' || instrumentType == 'OPTION';

    if (isDerivative) {
      final lotSize = await FoInstrumentsService().getLotSize(symbol);
      int tradeQtyLots = (quantity / lotSize).toInt();
      int tradeSideSign = side == 'buy' ? 1 : -1;

      // 1. Fetch existing position
      final existingResponse = await client
          .from('fo_positions')
          .select()
          .eq('user_id', user.id)
          .eq('symbol', symbol)
          .eq('instrument_type', instrumentType)
          .eq('option_type', optionType ?? '')
          .eq('strike_price', strikePrice ?? 0.0)
          .eq('expiry_date', expiryDate ?? '')
          .eq('is_settled', false)
          .maybeSingle();

      FoPosition? existingPos;
      if (existingResponse != null) {
        existingPos = FoPosition.fromJson(Map<String, dynamic>.from(existingResponse as Map));
      }

      final int existingQty = existingPos?.netQty ?? 0;
      final double existingAvg = existingPos?.avgEntryPrice ?? 0.0;

      // Exit-order handling: force a deterministic opposite-side close.
      // Gated entirely behind isExitOrder so all non-exit (open/add) behavior
      // is byte-for-byte unchanged.
      if (isExitOrder) {
        // Resolve the held position first. A null/zero position means there is
        // nothing to close — fail clearly instead of silently opening a new
        // position (kills the position-lookup-miss class of the bug).
        if (existingPos == null || existingQty == 0) {
          throw Exception('No open position to exit');
        }
        // Force the trade onto the side opposite the held direction so that
        // (existingQty * tradeSideSign) < 0 and execution lands deterministically
        // in the reduce/close branch. Record the matching side: 'sell' to close a
        // long, 'buy' to cover a short.
        tradeSideSign = existingQty > 0 ? -1 : 1;
        side = existingQty > 0 ? 'sell' : 'buy';
        // Clamp the closing lots so newNetQty moves toward zero and never
        // overshoots into a reverse position (full close => 0).
        tradeQtyLots = math.min(tradeQtyLots.abs(), existingQty.abs());
      }

      final int newNetQty = existingQty + (tradeQtyLots * tradeSideSign);

      double newAvgEntryPrice = 0.0;
      double realizedPnl = 0.0;
      double walletDebit = 0.0;
      double walletCredit = 0.0;
      double marginBlocked = 0.0;

      // Check if opening/adding vs closing/reducing
      if (existingQty == 0 || (existingQty * tradeSideSign) > 0) {
        // Opening new position or adding to it
        newAvgEntryPrice = existingQty == 0
            ? execPrice
            : ((existingAvg * existingQty.abs()) + (execPrice * tradeQtyLots)) / (existingQty.abs() + tradeQtyLots);

        if (instrumentType == 'OPTION' && newNetQty > 0) {
          // Option buyer - pays 100% premium upfront, marginBlocked is 0
          marginBlocked = 0.0;
          walletDebit = execPrice * quantity;
        } else if (instrumentType == 'OPTION' && newNetQty < 0) {
          // Option seller - blocks 15% margin, receives premium
          marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
          final double oldMargin = existingPos?.marginBlocked ?? 0.0;
          final double marginDelta = marginBlocked - oldMargin;
          final double premiumReceived = execPrice * quantity;
          if (premiumReceived >= marginDelta) {
            walletCredit = premiumReceived - marginDelta;
            walletDebit = 0.0;
          } else {
            walletDebit = marginDelta - premiumReceived;
            walletCredit = 0.0;
          }
        } else {
          // Futures trader - blocks 15% margin
          marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
          final double oldMargin = existingPos?.marginBlocked ?? 0.0;
          walletDebit = marginBlocked - oldMargin;
        }
      } else {
        // Reducing or closing position
        newAvgEntryPrice = existingAvg;
        final int closedQtyLots = tradeQtyLots.abs() > existingQty.abs() ? existingQty.abs() : tradeQtyLots.abs();
        final int remainingQtyLots = tradeQtyLots.abs() - closedQtyLots;

        realizedPnl = (existingQty > 0 ? (execPrice - existingAvg) : (existingAvg - execPrice)) * closedQtyLots * lotSize;

        if (newNetQty == 0) {
          // Complete close
          marginBlocked = 0.0;
          if (instrumentType == 'OPTION' && existingQty > 0) {
            // Long option close - option buyer receives premium back
            walletCredit = execPrice * closedQtyLots * lotSize;
          } else if (instrumentType == 'OPTION' && existingQty < 0) {
            // Short option close - release margin, pay premium to buy back
            final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
            final double netImpact = releasedMargin - (execPrice * closedQtyLots * lotSize);
            if (netImpact >= 0) {
              walletCredit = netImpact;
            } else {
              walletDebit = netImpact.abs();
            }
          } else {
            // Futures close - release margin + realizedPnl
            final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
            final double netImpact = releasedMargin + realizedPnl;
            if (netImpact >= 0) {
              walletCredit = netImpact;
            } else {
              walletDebit = netImpact.abs();
            }
          }
        } else if (newNetQty * existingQty > 0) {
          // Partial reduction (same direction)
          if (instrumentType == 'OPTION' && existingQty > 0) {
            // Option buyer reduces long position
            marginBlocked = 0.0;
            walletCredit = execPrice * closedQtyLots * lotSize;
          } else if (instrumentType == 'OPTION' && existingQty < 0) {
            // Option seller reduces short position - release partial margin, pay premium to buy back
            marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
            final double releasedMargin = (existingPos?.marginBlocked ?? 0.0) - marginBlocked;
            final double netImpact = releasedMargin - (execPrice * closedQtyLots * lotSize);
            if (netImpact >= 0) {
              walletCredit = netImpact;
            } else {
              walletDebit = netImpact.abs();
            }
          } else {
            // Futures reduces position
            marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
            final double releasedMargin = (existingPos?.marginBlocked ?? 0.0) - marginBlocked;
            final double netImpact = releasedMargin + realizedPnl;
            if (netImpact >= 0) {
              walletCredit = netImpact;
            } else {
              walletDebit = netImpact.abs();
            }
          }
        } else {
          // Over-close: position switches direction
          // Closed portion first
          double closedPortionNetImpact = 0.0;
          if (instrumentType == 'OPTION' && existingQty > 0) {
            closedPortionNetImpact = execPrice * closedQtyLots * lotSize;
          } else if (instrumentType == 'OPTION' && existingQty < 0) {
            final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
            closedPortionNetImpact = releasedMargin - (execPrice * closedQtyLots * lotSize);
          } else {
            final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
            closedPortionNetImpact = releasedMargin + realizedPnl;
          }

          // Opened portion next
          newAvgEntryPrice = execPrice;
          double openedPortionDebit = 0.0;
          double openedPortionCredit = 0.0;
          if (instrumentType == 'OPTION' && newNetQty > 0) {
            marginBlocked = 0.0;
            openedPortionDebit = execPrice * remainingQtyLots * lotSize;
          } else if (instrumentType == 'OPTION' && newNetQty < 0) {
            // Opening short option - block margin, credit premium
            marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
            final double premiumReceived = execPrice * remainingQtyLots * lotSize;
            if (premiumReceived >= marginBlocked) {
              openedPortionCredit = premiumReceived - marginBlocked;
            } else {
              openedPortionDebit = marginBlocked - premiumReceived;
            }
          } else {
            marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
            openedPortionDebit = marginBlocked;
          }

          final double netImpact = closedPortionNetImpact + openedPortionCredit - openedPortionDebit;
          if (netImpact >= 0) {
            walletCredit = netImpact;
          } else {
            walletDebit = netImpact.abs();
          }
        }
      }

      // Check user balance and adjust credit/debit with charges
      double finalDebit = walletDebit;
      double finalCredit = walletCredit;
      if (totalCharges > 0) {
        if (walletCredit >= totalCharges) {
          finalCredit = walletCredit - totalCharges;
        } else {
          finalCredit = 0.0;
          finalDebit = walletDebit + (totalCharges - walletCredit);
        }
      }

      // Closing portion of an exit must never be blocked on balance — closing
      // reduces exposure and releases capital. Preserve the throw for non-exits.
      if (!isExitOrder && profile.walletBalance + finalCredit - finalDebit < 0) {
        throw Exception('Insufficient wallet balance. Required net impact (including charges): ₹${(finalDebit - finalCredit).toStringAsFixed(2)}');
      }

      final positionJson = {
        'symbol': symbol,
        'instrument_type': instrumentType,
        'option_type': optionType ?? '',
        'strike_price': strikePrice ?? 0.0,
        'expiry_date': expiryDate ?? '',
        'lot_size': lotSize,
        'net_qty': newNetQty,
        'avg_entry_price': newAvgEntryPrice,
      };

      final orderJson = {
        'symbol': symbol,
        'name': name,
        'market': market,
        'side': side,
        'quantity': quantity,
        'price': execPrice,
        'total': total,
        'realized_pnl': realizedPnl,
        'status': 'executed',
        'order_type': isMarket ? 'market' : 'limit',
        'instrument_type': instrumentType,
        'strike_price': strikePrice ?? 0.0,
        'option_type': optionType ?? '',
        'expiry_date': expiryDate ?? '',
        'execution_price_source': priceSource,
        'execution_reference_price': currentPrice,
        'nse_contract_date': nseContractDate,
        'charge_config_id': _activeChargeConfigId,
        'brokerage': charges['brokerage'],
        'stamp_duty': charges['stamp_duty'],
        'tax_charges': charges['tax_charges'],
        'total_charges': totalCharges,
      };

      // Released margin: with the forced exit routing the close branch sets
      // marginBlocked to the smaller (or zero) value, so oldMargin - newMargin is
      // the capital returned to the wallet. Stays 0.0 for non-exits (unchanged).
      final double marginReleased = isExitOrder
          ? math.max(0.0, (existingPos?.marginBlocked ?? 0.0) - marginBlocked)
          : 0.0;

      final Map<String, dynamic> rpcParams = {
        'p_user_id': user.id,
        'p_wallet_debit': finalDebit,
        'p_wallet_credit': finalCredit,
        'p_margin_blocked': marginBlocked,
        'p_margin_released': marginReleased,
        'p_position_data': positionJson,
        'p_order_data': orderJson,
      };
      // Bypass the RPC's internal balance guard only for exits. Omitted for
      // non-exits so their call signature is byte-for-byte identical (the RPC
      // param defaults to FALSE).
      if (isExitOrder) {
        rpcParams['p_skip_balance_check'] = true;
      }

      await client.rpc('place_fo_order_transaction', params: rpcParams);

      final orderResponse = await client
          .from('orders')
          .select()
          .eq('user_id', user.id)
          .eq('symbol', symbol)
          .order('executed_at', ascending: false)
          .limit(1)
          .maybeSingle();

      if (orderResponse == null) throw Exception('Could not place order');
      final placedOrder = Order.fromJson(Map<String, dynamic>.from(orderResponse as Map));

      return placedOrder;
    }

    final double marginPct = 1.0;
    final double marginRequired = total * marginPct;
    double realizedPnl = 0.0;

    // Exit-order handling (equity): force a deterministic opposite-side close.
    // Gated entirely behind isExitOrder so all non-exit (open/add/normal sell)
    // behavior is byte-for-byte unchanged. Resolve the held holding first and
    // derive the side from its sign: 'sell' closes a long (quantity > 0),
    // 'buy' covers a short (quantity < 0). A null/zero holding means there is
    // nothing to close — fail clearly instead of opening a new position.
    if (isExitOrder) {
      final existingExit = await client
          .from('holdings')
          .select()
          .eq('user_id', user.id)
          .eq('symbol', symbol)
          .eq('market', market)
          .maybeSingle();
      if (existingExit == null) {
        throw Exception('No open position to exit');
      }
      final exitQty =
          ((Map<String, dynamic>.from(existingExit as Map))['quantity'] as num)
              .toDouble();
      if (exitQty == 0) {
        throw Exception('No open position to exit');
      }
      // Oppose the held direction so execution lands in the close/reduce path.
      side = exitQty > 0 ? 'sell' : 'buy';
    }

    if (side == 'buy') {
      final existing = await client
          .from('holdings')
          .select()
          .eq('user_id', user.id)
          .eq('symbol', symbol)
          .eq('market', market)
          .maybeSingle();
      if (existing == null) {
        if (profile.walletBalance < marginRequired + totalCharges) {
          throw Exception('Insufficient wallet balance. Required (total + charges): ₹${(marginRequired + totalCharges).toStringAsFixed(2)}');
        }
        await client
            .from('profiles')
            .update({'wallet_balance': profile.walletBalance - total - totalCharges})
            .eq('id', user.id);
        await client.from('holdings').insert({
          'user_id': user.id,
          'symbol': symbol,
          'market': market,
          'quantity': quantity,
          'avg_price': execPrice,
          'name': name,
          'instrument_type': instrumentType,
          'strike_price': strikePrice,
          'option_type': optionType,
          'expiry_date': expiryDate,
        });
      } else {
        final existingMap = Map<String, dynamic>.from(existing as Map);
        final oldQuantity = (existingMap['quantity'] as num).toDouble();
        final oldAvg = (existingMap['avg_price'] as num).toDouble();

        if (oldQuantity < 0) {
          // Covering short position
          final coverQty = quantity > -oldQuantity ? -oldQuantity : quantity;
          // On an exit, never open a reverse position: clamp the closed lots to
          // the held quantity so no surplus buy remains.
          final remainingBuyQty = isExitOrder ? 0.0 : quantity - coverQty;

          // Margin model: covering returns the blocked margin plus realised P&L.
          // Closing never costs buyback cash, so it is not gated on balance.
          final double releasedMargin = coverQty * oldAvg;
          realizedPnl += (oldAvg - execPrice) * coverQty;

          final double resultingBalance = profile.walletBalance + releasedMargin + realizedPnl - totalCharges;

          await client
              .from('profiles')
              .update({
                'wallet_balance': resultingBalance,
                'total_realized_pnl': profile.totalRealizedPnl + realizedPnl - totalCharges,
              })
              .eq('id', user.id);

          final newQty = oldQuantity + coverQty;
          if (newQty.abs() < 0.00000001) {
            await client
                .from('holdings')
                .delete()
                .eq('user_id', user.id)
                .eq('symbol', symbol)
                .eq('market', market);
          } else {
            await client
                .from('holdings')
                .update({'quantity': newQty})
                .eq('user_id', user.id)
                .eq('symbol', symbol)
                .eq('market', market);
          }

          if (remainingBuyQty > 0) {
            final remainingTotal = remainingBuyQty * execPrice;
            final remainingMargin = remainingTotal * marginPct;
            final updatedProfile = await getUserProfile();
            if (updatedProfile != null) {
              if (updatedProfile.walletBalance < remainingMargin) {
                throw Exception('Insufficient wallet balance for remaining buy. Required: ₹${remainingMargin.toStringAsFixed(0)}');
              }
              await client
                  .from('profiles')
                  .update({
                    'wallet_balance':
                        updatedProfile.walletBalance - remainingTotal,
                  })
                  .eq('id', user.id);
              await client.from('holdings').insert({
                'user_id': user.id,
                'symbol': symbol,
                'market': market,
                'quantity': remainingBuyQty,
                'avg_price': execPrice,
                'name': name,
                'instrument_type': instrumentType,
                'strike_price': strikePrice,
                'option_type': optionType,
                'expiry_date': expiryDate,
              });
            }
          }
        } else {
          // Adding to long position
          if (profile.walletBalance < marginRequired + totalCharges) {
            throw Exception('Insufficient wallet balance. Required (total + charges): ₹${(marginRequired + totalCharges).toStringAsFixed(2)}');
          }
          await client
              .from('profiles')
              .update({'wallet_balance': profile.walletBalance - total - totalCharges})
              .eq('id', user.id);
          final newQuantity = oldQuantity + quantity;
          final newAvg = newQuantity > 0
              ? ((oldAvg * oldQuantity) + (execPrice * quantity)) / newQuantity
              : execPrice;
          await client
              .from('holdings')
              .update({
                'quantity': newQuantity,
                'avg_price': newAvg,
                'name': name,
              })
              .eq('user_id', user.id)
              .eq('symbol', symbol)
              .eq('market', market);
        }
      }
    } else {
      final existing = await client
          .from('holdings')
          .select()
          .eq('user_id', user.id)
          .eq('symbol', symbol)
          .eq('market', market)
          .maybeSingle();
      if (existing == null) {
        // Open new short position — require margin
        if (profile.walletBalance < marginRequired + totalCharges) {
          throw Exception('Insufficient margin to short sell (including charges). Required: ₹${(marginRequired + totalCharges).toStringAsFixed(2)}');
        }
        // Margin model: opening a short blocks margin (money out); it does NOT
        // credit the sale proceeds. marginRequired == notional for equity/crypto.
        await client
            .from('profiles')
            .update({'wallet_balance': profile.walletBalance - marginRequired - totalCharges})
            .eq('id', user.id);
        await client.from('holdings').insert({
          'user_id': user.id,
          'symbol': symbol,
          'market': market,
          'quantity': -quantity,
          'avg_price': execPrice,
          'name': name,
          'instrument_type': instrumentType,
          'strike_price': strikePrice,
          'option_type': optionType,
          'expiry_date': expiryDate,
        });
      } else {
        final existingMap = Map<String, dynamic>.from(existing as Map);
        final oldQuantity = (existingMap['quantity'] as num).toDouble();
        final oldAvg = (existingMap['avg_price'] as num).toDouble();

        if (oldQuantity > 0) {
          // Selling to close/reduce long position
          final sellQty = quantity > oldQuantity ? oldQuantity : quantity;
          // On an exit, never open a reverse (short) position: clamp the closed
          // lots to the held quantity so no surplus sell remains.
          final remainingSellQty = isExitOrder ? 0.0 : quantity - sellQty;

          realizedPnl += (execPrice - oldAvg) * sellQty;
          await client
              .from('profiles')
              .update({
                'wallet_balance': profile.walletBalance + (sellQty * execPrice) - totalCharges,
                'total_realized_pnl': profile.totalRealizedPnl + realizedPnl - totalCharges,
              })
              .eq('id', user.id);

          final newQty = oldQuantity - sellQty;
          if (newQty.abs() < 0.00000001) {
            await client
                .from('holdings')
                .delete()
                .eq('user_id', user.id)
                .eq('symbol', symbol)
                .eq('market', market);
          } else {
            await client
                .from('holdings')
                .update({'quantity': newQty, 'avg_price': oldAvg, 'name': name})
                .eq('user_id', user.id)
                .eq('symbol', symbol)
                .eq('market', market);
          }

          if (remainingSellQty > 0) {
            final remainingTotal = remainingSellQty * execPrice;
            final remainingMargin = remainingTotal * marginPct;
            final updatedProfile = await getUserProfile();
            if (updatedProfile != null) {
              if (updatedProfile.walletBalance < remainingMargin) {
                throw Exception('Insufficient margin for remaining short. Required: ₹${remainingMargin.toStringAsFixed(0)}');
              }
              await client
                  .from('profiles')
                  .update({
                    'wallet_balance':
                        updatedProfile.walletBalance - remainingMargin,
                  })
                  .eq('id', user.id);
              await client.from('holdings').insert({
                'user_id': user.id,
                'symbol': symbol,
                'market': market,
                'quantity': -remainingSellQty,
                'avg_price': execPrice,
                'name': name,
                'instrument_type': instrumentType,
                'strike_price': strikePrice,
                'option_type': optionType,
                'expiry_date': expiryDate,
              });
            }
          }
        } else {
          // Adding to existing short position
          if (profile.walletBalance < marginRequired + totalCharges) {
            throw Exception('Insufficient margin to add to short. Required (total + charges): ₹${(marginRequired + totalCharges).toStringAsFixed(2)}');
          }
          // Margin model: adding to a short blocks additional margin (money out).
          await client
              .from('profiles')
              .update({'wallet_balance': profile.walletBalance - marginRequired - totalCharges})
              .eq('id', user.id);
          final newQuantity = oldQuantity - quantity;
          final oldQtyAbs = oldQuantity.abs();
          final newAvg = (oldQtyAbs + quantity) > 0
              ? ((oldAvg * oldQtyAbs) + (execPrice * quantity)) /
                    (oldQtyAbs + quantity)
              : execPrice;
          await client
              .from('holdings')
              .update({
                'quantity': newQuantity,
                'avg_price': newAvg,
                'name': name,
              })
              .eq('user_id', user.id)
              .eq('symbol', symbol)
              .eq('market', market);
        }
      }
    }

    final order = await client
        .from('orders')
        .insert({
          'user_id': user.id,
          'symbol': symbol,
          'name': name,
          'market': market,
          'side': side,
          'quantity': quantity,
          'price': execPrice,
          'total': total,
          'realized_pnl': realizedPnl,
          'status': 'executed',
          'order_type': isMarket ? 'market' : 'limit',
          'executed_at': DateTime.now().toUtc().toIso8601String(),
          'instrument_type': instrumentType,
          'strike_price': strikePrice,
          'option_type': optionType,
          'expiry_date': expiryDate,
          'execution_price_source': priceSource,
          'execution_reference_price': currentPrice,
          'nse_contract_date': nseContractDate,
          'charge_config_id': _activeChargeConfigId,
          'brokerage': charges['brokerage'],
          'stamp_duty': charges['stamp_duty'],
          'tax_charges': charges['tax_charges'],
          'total_charges': totalCharges,
        })
        .select()
        .maybeSingle();

    if (order == null) throw Exception('Could not place order');
    final placedOrder = Order.fromJson(Map<String, dynamic>.from(order as Map));

    return placedOrder;
  }

  // In-flight guard (same isolate): coalesce overlapping invocations from
  // getOrders() + getHoldings() + multiple screens into a single run so a
  // still-pending row cannot be read and executed by more than one pass.
  Future<List<Order>>? _pendingRun;

  Future<List<Order>> executePendingOrders() {
    // Step 3: execution is fully server-side. place-order triggers it on
    // placement and a cron runs every minute, so the phone no longer executes
    // orders or writes money rows. (Legacy on-device path kept behind the flag.)
    if (_serverExecOnly) return Future.value(<Order>[]);
    final running = _pendingRun;
    if (running != null) return running;
    final run = _executePendingOrdersInner()
        .whenComplete(() => _pendingRun = null);
    _pendingRun = run;
    return run;
  }

  Future<List<Order>> _executePendingOrdersInner() async {
    if (!MarketHours.isOpen('stock') && !MarketHours.isOpen('crypto')) {
      return [];
    }
    final user = currentUser;
    if (user == null) return [];

    final executedOrders = <Order>[];
    final pending = await client
        .from('orders')
        .select()
        .eq('user_id', user.id)
        .eq('status', 'pending');
    final pendingList = pending as List<dynamic>;
    if (pendingList.isEmpty) return [];

    // Pre-warm quotes for every unique underlying IN PARALLEL before the loop.
    // MarketService.quote caches results for a few seconds, so the per-order
    // pricing below then hits the cache instead of making serial network calls.
    // This is what removed the growing delay on buy/sell + refresh once pending
    // limit orders started accumulating.
    final underlyingsToWarm = <String>{};
    for (final raw in pendingList) {
      final row = Map<String, dynamic>.from(raw as Map);
      final sym = row['symbol'] as String? ?? '';
      final mkt = row['market'] as String? ?? 'stock';
      final itype = row['instrument_type'] as String? ?? 'EQUITY';
      final u = itype == 'EQUITY' ? sym : foUnderlying(sym);
      underlyingsToWarm.add('$u\x1F$mkt');
    }
    await Future.wait(underlyingsToWarm.map((k) {
      final p = k.split('\x1F');
      return MarketService.quote(p[0], p[1]).then<void>((_) {}).catchError((_) {});
    }));

    for (final raw in pendingList) {
      final row = Map<String, dynamic>.from(raw as Map);
      final id = row['id'] as String;
      final symbol = row['symbol'] as String;
      final market = row['market'] as String? ?? 'stock';
      final side = row['side'] as String;
      final quantity = (row['quantity'] as num).toDouble();
      final instrumentType = row['instrument_type'] as String? ?? 'EQUITY';
      final strikePrice = (row['strike_price'] as num?)?.toDouble();
      final optionType = row['option_type'] as String?;
      final expiryDate = row['expiry_date'] as String?;
      final orderType = row['order_type'] as String? ?? 'market';
      // Same precedence as the server executor: `limit_price` is the trigger and
      // `price` is only a fallback for rows written before that column existed.
      // Reading `price` first is what let this path disagree with the server
      // about the same order after a modification.
      final limitPrice = (row['limit_price'] as num?)?.toDouble() ??
          (row['price'] as num?)?.toDouble() ??
          0.0;
      final bool isExit = row['is_exit'] as bool? ?? false;

      if (!MarketHours.isOpen(market)) continue;

      // `claimed` is declared outside the try so the catch can inspect it:
      // a row claimed (pending -> executing) whose execution then fails is
      // marked 'failed' rather than being silently lost or left re-executable.
      bool claimed = false;
      try {
        // Atomic claim (cross-isolate/device): transition this row
        // pending -> executing before ANY mutation/RPC. Postgres serialises
        // the conditional update so exactly one pass claims the row; all
        // others match zero rows and skip. 'executing' is not in
        // ('filled','executed'), so it does NOT fire notify_order_executed().
        // Each order flows through exactly one branch below, so claimOrder()
        // is invoked at most once per row.
        Future<bool> claimOrder() async {
          final claim = await client
              .from('orders')
              .update({'status': 'executing'})
              .eq('id', id)
              .eq('status', 'pending')
              .select();
          if ((claim as List).isEmpty) return false;
          claimed = true;
          return true;
        }

        double execPrice = 0.0;
        String name = symbol;

        final bool isDerivative = instrumentType == 'FUTURE' || instrumentType == 'OPTION';
        final underlyingSymbol = isDerivative ? foUnderlying(symbol) : symbol;

        final quote = await MarketService.quote(underlyingSymbol, market);
        if (quote == null) continue;
        name = quote.name;

        if (isDerivative) {
          if (instrumentType == 'FUTURE') {
            double daysLeft = 15.0;
            if (expiryDate != null && expiryDate != 'PERPETUAL') {
              try {
                daysLeft = DateTime.parse(expiryDate).difference(DateTime.now()).inHours / 24.0;
              } catch (_) {}
            }
            execPrice = OptionPricing.futurePrice(spot: quote.price, daysToExpiry: daysLeft);
          } else {
            // Option — same Black-Scholes estimator used for display, so a
            // limit fills exactly when the displayed LTP reaches the limit.
            final strike = strikePrice ?? 0.0;
            double daysLeft = 7.0;
            if (expiryDate != null) {
              try {
                daysLeft = DateTime.parse(expiryDate).difference(DateTime.now()).inHours / 24.0;
              } catch (_) {}
            }
            await OptionVolService.ensure([underlyingSymbol]);
            execPrice = OptionPricing.positionMark(
              instrumentType: 'OPTION',
              optionType: optionType ?? 'CE',
              strike: strike,
              spot: quote.price,
              daysToExpiry: daysLeft,
              entryPrice: 0,
              underlying: underlyingSymbol,
              expiry: DateTime.tryParse(expiryDate ?? ''),
            );
          }
        } else {
          execPrice = quote.price;
        }

        if (orderType == 'limit') {
          if (side == 'buy' && execPrice > limitPrice) {
            continue;
          }
          if (side == 'sell' && execPrice < limitPrice) {
            continue;
          }
        }

        final total = execPrice * quantity;
        final double marginPct = isDerivative ? AppConstants.fnoMarginPct : AppConstants.equityMarginPct;
        final double marginRequired = total * marginPct;

        if (_activeChargeConfig == null) {
          await fetchActiveChargeConfig();
        }

        final Map<String, double> charges = (market == 'stock')
            ? calculateTransactionCharges(
                instrumentType: instrumentType,
                side: side,
                quantity: quantity,
                price: execPrice,
                isIntraday: false, // Pending orders are NRML/Delivery
              )
            : {
                'brokerage': 0.0,
                'stamp_duty': 0.0,
                'tax_charges': 0.0,
                'total_charges': 0.0,
              };
        final totalCharges = charges['total_charges'] ?? 0.0;

        final profile = await getUserProfile();
        if (profile == null) continue;

        double realizedPnl = 0.0;

        if (isDerivative) {
          final lotSize = await FoInstrumentsService().getLotSize(symbol);
          int tradeQtyLots = (quantity / lotSize).toInt();
          final tradeSideSign = side == 'buy' ? 1 : -1;

          // 1. Fetch existing position
          final existingResponse = await client
              .from('fo_positions')
              .select()
              .eq('user_id', user.id)
              .eq('symbol', symbol)
              .eq('instrument_type', instrumentType)
              .eq('option_type', optionType ?? '')
              .eq('strike_price', strikePrice ?? 0.0)
              .eq('expiry_date', expiryDate ?? '')
              .eq('is_settled', false)
              .maybeSingle();

          FoPosition? existingPos;
          if (existingResponse != null) {
            existingPos = FoPosition.fromJson(Map<String, dynamic>.from(existingResponse as Map));
          }

          final int existingQty = existingPos?.netQty ?? 0;
          final double existingAvg = existingPos?.avgEntryPrice ?? 0.0;

          // Exit orders must never flip into a reverse position when they fire.
          // When this fill closes against the held position, clamp the closing
          // lots to the held quantity so newNetQty stops at 0 (a full/partial
          // close) and can never overshoot into an opposite-side position.
          if (isExit && existingQty != 0 && (existingQty * tradeSideSign) < 0) {
            tradeQtyLots = math.min(tradeQtyLots.abs(), existingQty.abs());
          }

          final int newNetQty = existingQty + (tradeQtyLots * tradeSideSign);

          double newAvgEntryPrice = 0.0;
          double walletDebit = 0.0;
          double walletCredit = 0.0;
          double marginBlocked = 0.0;

          // Check if opening/adding vs closing/reducing
          if (existingQty == 0 || (existingQty * tradeSideSign) > 0) {
            // Opening new position or adding to it
            newAvgEntryPrice = existingQty == 0
                ? execPrice
                : ((existingAvg * existingQty.abs()) + (execPrice * tradeQtyLots)) / (existingQty.abs() + tradeQtyLots);

            if (instrumentType == 'OPTION' && newNetQty > 0) {
              // Option buyer - pays 100% premium upfront, marginBlocked is 0
              marginBlocked = 0.0;
              walletDebit = execPrice * quantity;
            } else if (instrumentType == 'OPTION' && newNetQty < 0) {
              // Option seller - blocks 15% margin, receives premium
              marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
              final double oldMargin = existingPos?.marginBlocked ?? 0.0;
              final double marginDelta = marginBlocked - oldMargin;
              final double premiumReceived = execPrice * quantity;
              if (premiumReceived >= marginDelta) {
                walletCredit = premiumReceived - marginDelta;
                walletDebit = 0.0;
              } else {
                walletDebit = marginDelta - premiumReceived;
                walletCredit = 0.0;
              }
            } else {
              // Futures trader - blocks 15% margin
              marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
              final double oldMargin = existingPos?.marginBlocked ?? 0.0;
              walletDebit = marginBlocked - oldMargin;
            }

            // Validate the FULL incremental capital required at execPrice for
            // the added lots against the CURRENT available balance (not the
            // blended-average margin delta, which can understate the true
            // requirement when adding below the existing average). This runs
            // BEFORE claimOrder(), so an underfunded open/add is never claimed
            // and simply stays 'pending'. Closes/reduces stay exempt (handled
            // in the reducing/closing branch below) to preserve the prior
            // exit-position-order-fix exemption (Req 3.6).
            final addedLots = tradeQtyLots; // opening/adding adds |addedLots|
            final double requiredCapital = (instrumentType == 'OPTION' && newNetQty > 0)
                ? execPrice * quantity                     // long option: full premium
                : execPrice * addedLots * lotSize * AppConstants.fnoMarginPct;  // futures / short option: full margin on added lots
            if (profile.walletBalance < requiredCapital + totalCharges) {
              continue; // leave pending; insufficient true funds (un-claimed)
            }
          } else {
            // Reducing or closing position
            newAvgEntryPrice = existingAvg;
            final int closedQtyLots = tradeQtyLots.abs() > existingQty.abs() ? existingQty.abs() : tradeQtyLots.abs();
            final int remainingQtyLots = tradeQtyLots.abs() - closedQtyLots;

            realizedPnl = (existingQty > 0 ? (execPrice - existingAvg) : (existingAvg - execPrice)) * closedQtyLots * lotSize;

            if (newNetQty == 0) {
              // Complete close
              marginBlocked = 0.0;
              if (instrumentType == 'OPTION' && existingQty > 0) {
                // Long option close - option buyer receives premium back
                walletCredit = execPrice * closedQtyLots * lotSize;
              } else if (instrumentType == 'OPTION' && existingQty < 0) {
                // Short option close - release margin, pay premium to buy back
                final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
                final double netImpact = releasedMargin - (execPrice * closedQtyLots * lotSize);
                if (netImpact >= 0) {
                  walletCredit = netImpact;
                } else {
                  walletDebit = netImpact.abs();
                }
              } else {
                // Futures close - release margin + realizedPnl
                final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
                final double netImpact = releasedMargin + realizedPnl;
                if (netImpact >= 0) {
                  walletCredit = netImpact;
                } else {
                  walletDebit = netImpact.abs();
                }
              }
            } else if (newNetQty * existingQty > 0) {
              // Partial reduction (same direction)
              if (instrumentType == 'OPTION' && existingQty > 0) {
                // Option buyer reduces long position
                marginBlocked = 0.0;
                walletCredit = execPrice * closedQtyLots * lotSize;
              } else if (instrumentType == 'OPTION' && existingQty < 0) {
                // Option seller reduces short position - release partial margin, pay premium to buy back
                marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
                final double releasedMargin = (existingPos?.marginBlocked ?? 0.0) - marginBlocked;
                final double netImpact = releasedMargin - (execPrice * closedQtyLots * lotSize);
                if (netImpact >= 0) {
                  walletCredit = netImpact;
                } else {
                  walletDebit = netImpact.abs();
                }
              } else {
                // Futures reduces position
                marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
                final double releasedMargin = (existingPos?.marginBlocked ?? 0.0) - marginBlocked;
                final double netImpact = releasedMargin + realizedPnl;
                if (netImpact >= 0) {
                  walletCredit = netImpact;
                } else {
                  walletDebit = netImpact.abs();
                }
              }
            } else {
              // Over-close: position switches direction
              // Closed portion first
              double closedPortionNetImpact = 0.0;
              if (instrumentType == 'OPTION' && existingQty > 0) {
                closedPortionNetImpact = execPrice * closedQtyLots * lotSize;
              } else if (instrumentType == 'OPTION' && existingQty < 0) {
                final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
                closedPortionNetImpact = releasedMargin - (execPrice * closedQtyLots * lotSize);
              } else {
                final double releasedMargin = existingPos?.marginBlocked ?? 0.0;
                closedPortionNetImpact = releasedMargin + realizedPnl;
              }

              // Opened portion next
              newAvgEntryPrice = execPrice;
              double openedPortionDebit = 0.0;
              double openedPortionCredit = 0.0;
              if (instrumentType == 'OPTION' && newNetQty > 0) {
                marginBlocked = 0.0;
                openedPortionDebit = execPrice * remainingQtyLots * lotSize;
              } else if (instrumentType == 'OPTION' && newNetQty < 0) {
                // Opening short option - block margin, credit premium
                marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
                final double premiumReceived = execPrice * remainingQtyLots * lotSize;
                if (premiumReceived >= marginBlocked) {
                  openedPortionCredit = premiumReceived - marginBlocked;
                } else {
                  openedPortionDebit = marginBlocked - premiumReceived;
                }
              } else {
                marginBlocked = newAvgEntryPrice * newNetQty.abs() * lotSize * AppConstants.fnoMarginPct;
                openedPortionDebit = marginBlocked;
              }

              final double netImpact = closedPortionNetImpact + openedPortionCredit - openedPortionDebit;
              if (netImpact >= 0) {
                walletCredit = netImpact;
              } else {
                walletDebit = netImpact.abs();
              }
            }
          }

          // Check user balance and adjust credit/debit with charges
          double finalDebit = walletDebit;
          double finalCredit = walletCredit;
          if (totalCharges > 0) {
            if (walletCredit >= totalCharges) {
              finalCredit = walletCredit - totalCharges;
            } else {
              finalCredit = 0.0;
              finalDebit = walletDebit + (totalCharges - walletCredit);
            }
          }

          if (profile.walletBalance + finalCredit - finalDebit < 0) {
            continue;
          }

          final positionJson = {
            'symbol': symbol,
            'instrument_type': instrumentType,
            'option_type': optionType ?? '',
            'strike_price': strikePrice ?? 0.0,
            'expiry_date': expiryDate ?? '',
            'lot_size': lotSize,
            'net_qty': newNetQty,
            'avg_entry_price': newAvgEntryPrice,
          };

          final orderJson = {
            'symbol': symbol,
            'name': name,
            'market': market,
            'side': side,
            'quantity': quantity,
            'price': execPrice,
            'total': total,
            'realized_pnl': realizedPnl,
            'status': 'executed',
            'order_type': orderType,
            'instrument_type': instrumentType,
            'strike_price': strikePrice ?? 0.0,
            'option_type': optionType ?? '',
            'expiry_date': expiryDate ?? '',
            'charge_config_id': _activeChargeConfigId,
            'brokerage': charges['brokerage'],
            'stamp_duty': charges['stamp_duty'],
            'tax_charges': charges['tax_charges'],
            'total_charges': totalCharges,
          };

          // Claim the row (pending -> executing) before any mutation/RPC.
          // If another pass already claimed it, skip.
          if (!await claimOrder()) continue;

          await client.rpc('place_fo_order_transaction', params: {
            'p_user_id': user.id,
            'p_wallet_debit': finalDebit,
            'p_wallet_credit': finalCredit,
            'p_margin_blocked': marginBlocked,
            'p_margin_released': 0.0,
            'p_position_data': positionJson,
            'p_order_data': orderJson,
          });

          // RPC succeeded (it inserted the executed order, firing the trigger
          // once). Remove the claimed pending row. p_skip_balance_check stays
          // at its default FALSE so the RPC's FOR UPDATE balance guard remains
          // authoritative for opens/adds.
          await client.from('orders').delete().eq('id', id);

          // Fetch the newly inserted executed order to add to executedOrders list
          final orderResponse = await client
              .from('orders')
              .select()
              .eq('user_id', user.id)
              .eq('symbol', symbol)
              .order('executed_at', ascending: false)
              .limit(1)
              .maybeSingle();

          if (orderResponse != null) {
            final execOrder = Order.fromJson(Map<String, dynamic>.from(orderResponse as Map));
            executedOrders.add(execOrder);
          }
          continue;
        }

        if (side == 'buy') {
          final existing = await client
              .from('holdings')
              .select()
              .eq('user_id', user.id)
              .eq('symbol', symbol)
              .eq('market', market)
              .maybeSingle();
          if (existing == null) {
            if (profile.walletBalance < marginRequired + totalCharges) continue;
            if (!await claimOrder()) continue;
            await client
                .from('profiles')
                .update({'wallet_balance': profile.walletBalance - (isDerivative ? marginRequired : total) - totalCharges})
                .eq('id', user.id);
            await client.from('holdings').insert({
              'user_id': user.id,
              'symbol': symbol,
              'market': market,
              'quantity': quantity,
              'avg_price': execPrice,
              'name': name,
              'instrument_type': instrumentType,
              'strike_price': strikePrice,
              'option_type': optionType,
              'expiry_date': expiryDate,
            });
          } else {
            final m = Map<String, dynamic>.from(existing as Map);
            final oq = (m['quantity'] as num).toDouble();
            final oa = (m['avg_price'] as num).toDouble();

            if (oq < 0) {
              // Covering short position
              final coverQty = quantity > -oq ? -oq : quantity;
              final remainingBuyQty = quantity - coverQty;

              if (profile.walletBalance < (coverQty * execPrice) + totalCharges) continue;
              if (!await claimOrder()) continue;

              realizedPnl += (oa - execPrice) * coverQty;

              await client
                  .from('profiles')
                  .update({
                    'wallet_balance':
                        profile.walletBalance - (coverQty * execPrice) - totalCharges,
                    'total_realized_pnl':
                        profile.totalRealizedPnl + realizedPnl - totalCharges,
                  })
                  .eq('id', user.id);

              final newQty = oq + coverQty;
              if (newQty.abs() < 0.00000001) {
                await client
                    .from('holdings')
                    .delete()
                    .eq('user_id', user.id)
                    .eq('symbol', symbol)
                    .eq('market', market);
              } else {
                await client
                    .from('holdings')
                    .update({'quantity': newQty})
                    .eq('user_id', user.id)
                    .eq('symbol', symbol)
                    .eq('market', market);
              }

              if (remainingBuyQty > 0) {
                final remainingTotal = remainingBuyQty * execPrice;
                final remainingMargin = remainingTotal * marginPct;
                final updatedProfile = await getUserProfile();
                if (updatedProfile != null &&
                    updatedProfile.walletBalance >= remainingMargin) {
                  await client
                      .from('profiles')
                      .update({
                        'wallet_balance':
                            updatedProfile.walletBalance - (isDerivative ? remainingMargin : remainingTotal),
                      })
                      .eq('id', user.id);
                  await client.from('holdings').insert({
                    'user_id': user.id,
                    'symbol': symbol,
                    'market': market,
                    'quantity': remainingBuyQty,
                    'avg_price': execPrice,
                    'name': name,
                    'instrument_type': instrumentType,
                    'strike_price': strikePrice,
                    'option_type': optionType,
                    'expiry_date': expiryDate,
                  });
                }
              }
            } else {
              if (profile.walletBalance < marginRequired + totalCharges) continue;
              if (!await claimOrder()) continue;
              await client
                  .from('profiles')
                  .update({'wallet_balance': profile.walletBalance - (isDerivative ? marginRequired : total) - totalCharges})
                  .eq('id', user.id);
              final nq = oq + quantity;
              final na = nq > 0
                  ? ((oa * oq) + (execPrice * quantity)) / nq
                  : execPrice;
              await client
                  .from('holdings')
                  .update({'quantity': nq, 'avg_price': na, 'name': name})
                  .eq('user_id', user.id)
                  .eq('symbol', symbol)
                  .eq('market', market);
            }
          }
        } else {
          final existing = await client
              .from('holdings')
              .select()
              .eq('user_id', user.id)
              .eq('symbol', symbol)
              .eq('market', market)
              .maybeSingle();
          if (existing == null) {
            // Open new short position
            if (profile.walletBalance < marginRequired + totalCharges) continue;
            if (!await claimOrder()) continue;
            final double walletDelta = isDerivative ? -marginRequired : total;
            await client
                .from('profiles')
                .update({'wallet_balance': profile.walletBalance + walletDelta - totalCharges})
                .eq('id', user.id);
            await client.from('holdings').insert({
              'user_id': user.id,
              'symbol': symbol,
              'market': market,
              'quantity': -quantity,
              'avg_price': execPrice,
              'name': name,
              'instrument_type': instrumentType,
              'strike_price': strikePrice,
              'option_type': optionType,
              'expiry_date': expiryDate,
            });
          } else {
            final m = Map<String, dynamic>.from(existing as Map);
            final oq = (m['quantity'] as num).toDouble();
            final oa = (m['avg_price'] as num).toDouble();

            if (oq > 0) {
              // Selling to close/reduce long position
              final sellQty = quantity > oq ? oq : quantity;
              final remainingSellQty = quantity - sellQty;

              realizedPnl += (execPrice - oa) * sellQty;
              if (!await claimOrder()) continue;
              await client
                  .from('profiles')
                  .update({
                    'wallet_balance':
                        profile.walletBalance + (isDerivative ? (sellQty * oa * marginPct + realizedPnl) : (sellQty * execPrice)) - totalCharges,
                    'total_realized_pnl':
                        profile.totalRealizedPnl + realizedPnl - totalCharges,
                  })
                  .eq('id', user.id);

              final newQty = oq - sellQty;
              if (newQty.abs() < 0.00000001) {
                await client
                    .from('holdings')
                    .delete()
                    .eq('user_id', user.id)
                    .eq('symbol', symbol)
                    .eq('market', market);
              } else {
                await client
                    .from('holdings')
                    .update({'quantity': newQty, 'avg_price': oa, 'name': name})
                    .eq('user_id', user.id)
                    .eq('symbol', symbol)
                    .eq('market', market);
              }

              if (remainingSellQty > 0) {
                final remainingTotal = remainingSellQty * execPrice;
                final remainingMargin = remainingTotal * marginPct;
                final updatedProfile = await getUserProfile();
                if (updatedProfile != null &&
                    updatedProfile.walletBalance >= remainingMargin) {
                  await client
                      .from('profiles')
                      .update({
                        'wallet_balance':
                            updatedProfile.walletBalance - remainingMargin,
                      })
                      .eq('id', user.id);
                  await client.from('holdings').insert({
                    'user_id': user.id,
                    'symbol': symbol,
                    'market': market,
                    'quantity': -remainingSellQty,
                    'avg_price': execPrice,
                    'name': name,
                    'instrument_type': instrumentType,
                    'strike_price': strikePrice,
                    'option_type': optionType,
                    'expiry_date': expiryDate,
                  });
                }
              }
            } else {
              // Adding to short position
              if (profile.walletBalance < marginRequired + totalCharges) continue;
              if (!await claimOrder()) continue;
              await client
                  .from('profiles')
                  .update({'wallet_balance': profile.walletBalance - (isDerivative ? marginRequired : -total) - totalCharges})
                  .eq('id', user.id);
              final nq = oq - quantity;
              final oqAbs = oq.abs();
              final na = (oqAbs + quantity) > 0
                  ? ((oa * oqAbs) + (execPrice * quantity)) / (oqAbs + quantity)
                  : execPrice;
              await client
                  .from('holdings')
                  .update({'quantity': nq, 'avg_price': na, 'name': name})
                  .eq('user_id', user.id)
                  .eq('symbol', symbol)
                  .eq('market', market);
            }
          }
        }

        final updatedOrder = await client
            .from('orders')
            .update({
              'status': 'executed',
              'price': execPrice,
              'total': total,
              'realized_pnl': realizedPnl,
              'executed_at': DateTime.now().toUtc().toIso8601String(),
              'charge_config_id': _activeChargeConfigId,
              'brokerage': charges['brokerage'],
              'stamp_duty': charges['stamp_duty'],
              'tax_charges': charges['tax_charges'],
              'total_charges': totalCharges,
            })
            .eq('id', id)
            .select()
            .maybeSingle();

        if (updatedOrder != null) {
          final execOrder = Order.fromJson(
            Map<String, dynamic>.from(updatedOrder as Map),
          );
          executedOrders.add(execOrder);
        }
      } catch (e) {
        if (claimed) {
          await client
              .from('orders')
              .update({'status': 'failed'})
              .eq('id', id)
              .eq('status', 'executing');
        }
        continue; // proceed to next pending order
      }
    }
    return executedOrders;
  }

  /// Calls a server-side order endpoint and surfaces its message verbatim.
  ///
  /// Cancel and modify used to be direct table PATCHes. They could not stay that
  /// way: the RLS policy that permitted them (`USING (auth_uid() = user_id)`,
  /// no WITH CHECK, no column restriction) made "edit my order" and "rewrite my
  /// realized_pnl" the same privilege. The server is now the only writer.
  Future<Map<String, dynamic>> _invokeOrderFunction(
    String name,
    Map<String, dynamic> body, {
    // Only used when the server gave us nothing readable, which for a payment
    // must not say "order".
    String fallbackError = 'Could not update that order. Please try again.',
  }) async {
    Map<String, dynamic> data;
    try {
      final response = await client.functions.invoke(name, body: body);
      final raw = response.data;
      if (raw is Map) {
        data = Map<String, dynamic>.from(raw);
      } else if (raw is String && raw.isNotEmpty) {
        data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } else {
        throw Exception('The order service returned an empty response');
      }
    } on FunctionException catch (e) {
      // The server's own wording ("That order has already been filled.") is more
      // use to a user than a generic failure, so pass it through unchanged.
      final details = e.details;
      String msg = fallbackError;
      if (details is Map && details['error'] != null) {
        msg = details['error'].toString();
      } else if (details is String && details.isNotEmpty) {
        try {
          final parsed = jsonDecode(details);
          msg = (parsed is Map && parsed['error'] != null)
              ? parsed['error'].toString()
              : details;
        } catch (_) {
          msg = details;
        }
      }
      throw Exception(msg);
    }

    if (data['error'] != null) throw Exception(data['error'].toString());
    return data;
  }

  Future<void> cancelOrder(String orderId) async {
    await _invokeOrderFunction('cancel-order', {'orderId': orderId});
  }

  /// Edits a resting order's quantity and limit.
  ///
  /// Keeping `price` and `limit_price` in step is now the server's job, and it is
  /// not optional: the executor reads the trigger as `limit_price ?? price` while
  /// the app displays `price`, so letting them drift is what made a correct engine
  /// look broken. AEROENTER sell 500 was placed at 149 and modified to 145.80,
  /// but only `price` moved, so it went on being tested against 149 while the
  /// card read 145.80 — an LTP of 146.03 looked like a missed fill and was not.
  /// Rupees set aside for this user's waiting orders. Mirrors the rule in
  /// place_pending_order; zero when it can't be read, since the server decides.
  Future<double> cashSetAside() async {
    try {
      final user = currentUser;
      if (user == null) return 0;
      final rows = await client.from('orders').select('reserved_inr, waiting_reason').eq('user_id', user.id).eq('status', 'pending');
      return (rows as List)
          .where((r) => r['waiting_reason'] != 'insufficient_funds')
          .fold<double>(0, (sum, r) => sum + ((r['reserved_inr'] as num?)?.toDouble() ?? 0));
    } catch (_) {
      return 0;
    }
  }

  static String newClientOrderId() {
    final random = math.Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> modifyOrder({
    required String orderId,
    required double quantity,
    required double price,
    required bool isLimit,
    double? triggerPrice,
    double? amount,
  }) async {
    await _invokeOrderFunction('modify-order', {
      'orderId': orderId,
      // An amount order has no share count to send: the fill decides it.
      if (amount == null) 'quantity': quantity,
      'amount': ?amount,
      'triggerPrice': ?triggerPrice,
      // Omitted for a market order: it has no trigger, and the server rejects a
      // price change on one rather than storing a limit it should not have.
      if (isLimit) 'price': price,
    });
  }

  Future<Map<String, dynamic>> createSubscriptionOrder(String planId) async {
    final plans = {
      'titan_1l': {
        'id': 'titan_1l',
        'name': 'Starter Boost',
        'price': 199,
        'cash': 100000,
        'is_mock': true,
      },
      'titan_5l': {
        'id': 'titan_5l',
        'name': 'Titan Plus',
        'price': 599,
        'cash': 500000,
        'is_mock': true,
      },
      'titan_pro': {
        'id': 'titan_pro',
        'name': 'Pro Launch',
        'price': 999,
        'cash': 1000000,
        'is_mock': true,
      },
    };
    final plan = plans[planId] ?? plans['titan_1l']!;
    return {
      'id': '${plan['id']}_${DateTime.now().millisecondsSinceEpoch}',
      'plan': plan,
      'is_mock': true,
    };
  }

  Future<Map<String, dynamic>> activateSubscription({
    required String planId,
    String? orderId,
  }) async {
    final user = currentUser;
    if (user == null) {
      throw Exception('No authenticated user');
    }

    final profile = await getUserProfile();
    if (profile == null) {
      throw Exception('Profile not found');
    }

    final planCash = planId == 'titan_5l'
        ? 500000.0
        : planId == 'titan_pro'
        ? 1000000.0
        : 100000.0;
    // Wallet writes are server-only (Step 3). The validated RPC credits the
    // caller's wallet by the plan amount it determines server-side.
    await client.rpc('activate_subscription', params: {'p_plan_id': planId});

    return {
      'message':
          'Subscription activated and ₹${planCash.toStringAsFixed(0)} credited to your wallet.',
    };
  }

  Future<void> creditDemoCash(double amount) async {
    final user = currentUser;
    if (user == null) {
      throw Exception('No authenticated user');
    }
    // Wallet writes are server-only (Step 3): credit via the validated RPC.
    await client.rpc('credit_demo_cash', params: {'p_amount': amount});
  }

  /// The user's wallet statement, newest first: every change to their demo cash
  /// balance, from the append-only `wallet_transactions` ledger.
  ///
  /// This is deliberately NOT the orders list. The Wallet tab used to render
  /// `getOrders()` under a "Transaction History" heading, which duplicated the
  /// Orders screen and still omitted every non-trade movement (signup bonus,
  /// referral credit, claimed rewards) because no record of those existed.
  ///
  /// Returns an empty list on ANY failure, including the table not existing.
  /// That is load-bearing: the ledger arrives in a migration, so a build can
  /// ship before it is applied and the Wallet tab must still work.
  Future<List<Map<String, dynamic>>> getWalletTransactions({int limit = 50}) async {
    final user = currentUser;
    if (user == null) return [];
    try {
      DiagnosticsService.noteDbCall('wallet_transactions.select');
      final rows = await client
          .from('wallet_transactions')
          .select(
              'id, amount, balance_before, balance_after, kind, description, created_at')
          .eq('user_id', user.id)
          .order('created_at', ascending: false)
          .limit(limit);
      return (rows as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (e) {
      debugPrint(
          'getWalletTransactions failed (ledger may not be migrated yet): $e');
      return [];
    }
  }

  Future<void> purchasePackage(
    String packageName,
    double packagePrice,
    double cashAmount,
  ) async {
    final user = currentUser;
    if (user == null) {
      throw Exception('No authenticated user');
    }

    final profile = await getUserProfile();
    if (profile == null) {
      throw Exception('Profile not found');
    }

    // 1. Credit the user's wallet (server-only via validated RPC — Step 3)
    await client.rpc('credit_demo_cash', params: {'p_amount': cashAmount});

    // 2. Check if user was referred by someone
    if (profile.referredBy != null && profile.referredBy!.isNotEmpty) {
      final commissionAmt = 0.2 * packagePrice;
      await client.from('referral_commissions').insert({
        'referrer_id': profile.referredBy,
        'referred_id': user.id,
        'package_name': packageName,
        'package_price': packagePrice,
        'commission_amount': commissionAmt,
        'status': 'unclaimed',
      });
    }
  }

  Future<List<Map<String, dynamic>>> getHistory(
    String symbol,
    String market,
    String range,
  ) async {
    return await MarketService.getHistory(symbol, market, range);
  }

  Future<void> submitSupportTicket({
    required String type,
    required String title,
    required String content,
    String? imageUrl,
  }) async {
    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');
    await client.from('support_tickets').insert({
      'user_id': user.id,
      'email': user.email ?? 'unknown',
      'type': type,
      'title': title,
      'content': content,
      'image_url': imageUrl,
    });
  }

  Future<String?> uploadTicketAttachment(String path, Uint8List bytes) async {
    final user = currentUser;
    if (user == null) return null;
    final fileExtension = path.split('.').last;
    final fileName =
        '${user.id}_${DateTime.now().millisecondsSinceEpoch}.$fileExtension';

    await client.storage
        .from('support_attachments')
        .uploadBinary(
          fileName,
          bytes,
          fileOptions: FileOptions(
            contentType: fileExtension == 'png' ? 'image/png' : 'image/jpeg',
            upsert: true,
          ),
        );

    return client.storage.from('support_attachments').getPublicUrl(fileName);
  }

  Future<List<Map<String, dynamic>>> getSupportTickets() async {
    final rows = await client
        .from('support_tickets')
        .select('*')
        .order('created_at', ascending: false);
    return (rows as List<dynamic>)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }
  Future<void> toggleTicketResolved(String ticketId, bool resolved) async {
    await client.from('support_tickets').update({
      'resolved': resolved,
    }).eq('id', ticketId);
  }

  Future<void> sendReward({
    required String email,
    required double amount,
    required String message,
  }) async {
    // 1. Find profile by email
    final profile = await client
        .from('profiles')
        .select('id')
        .eq('email', email.trim().toLowerCase())
        .maybeSingle();

    if (profile == null) {
      throw Exception('No account found with email $email');
    }

    final targetUserId = profile['id'] as String;

    // 2. Insert rewards record
    await client.from('rewards').insert({
      'user_id': targetUserId,
      'amount': amount,
      'message': message,
      'is_claimed': false,
    });

    // 3. Create notification for the user
    await client.from('notifications').insert({
      'user_id': targetUserId,
      'title': 'Bug Bounty Reward Received! 🎉',
      'body': 'You have been awarded ₹${amount.toStringAsFixed(0)}: $message',
      'is_read': false,
      'action_type': 'reward',
    });
  }

  Future<List<Map<String, dynamic>>> checkUnclaimedRewards() async {
    final user = currentUser;
    if (user == null) return [];
    final rows = await client
        .from('rewards')
        .select('*')
        .eq('user_id', user.id)
        .eq('is_claimed', false);
    return (rows as List<dynamic>)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<void> claimReward(String rewardId, double amount) async {
    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');
    // Reward claim is server-only (Step 3): the validated RPC checks the reward
    // belongs to the caller and is unclaimed, then credits the wallet atomically.
    await client.rpc('claim_reward', params: {'p_reward_id': rewardId});
  }

  // ── Gamification ──────────────────────────────────────────────────────────
  // Challenge conditions are evaluated entirely server-side. The client can ask
  // for a re-evaluation but cannot choose what it earns, and repeat grants are
  // blocked by a UNIQUE(user_id, challenge_key, cycle) index rather than by
  // client-side bookkeeping.

  /// Catalogue plus this user's progress, in one round trip.
  Future<List<Challenge>> getMyChallenges() async {
    try {
      final rows = await client.rpc('get_my_challenges');
      return (rows as List<dynamic>)
          .map((e) => Challenge.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      debugPrint('getMyChallenges failed: $e');
      return [];
    }
  }

  /// Recomputes every challenge for the signed-in user and grants what is newly
  /// earned. Returns the number of grants made. Cheap and idempotent, so it is
  /// safe to call after an order fills or when the Challenges screen opens.
  Future<int> evaluateChallenges() async {
    try {
      final result = await client.rpc('evaluate_challenges');
      return result is int ? result : int.tryParse('$result') ?? 0;
    } catch (e) {
      debugPrint('evaluateChallenges failed: $e');
      return 0;
    }
  }

  /// Advances the daily login streak (no-op if already counted today) and
  /// evaluates challenges. Returns the current streak length.
  Future<int> touchLoginStreak() async {
    try {
      final result = await client.rpc('touch_login_streak');
      return result is int ? result : int.tryParse('$result') ?? 0;
    } catch (e) {
      debugPrint('touchLoginStreak failed: $e');
      return 0;
    }
  }

  /// Grants the Glossary Graduate challenge. The quiz is marked in the app but
  /// the reward amount and the one-shot limit stay server-side.
  Future<bool> awardGlossaryQuiz() async {
    try {
      final result = await client.rpc('award_glossary_quiz');
      return result == true;
    } catch (e) {
      debugPrint('awardGlossaryQuiz failed: $e');
      return false;
    }
  }

  // ── User preferences (display currency, preferred markets, onboarding) ─────
  // Writes go through a validated RPC because `profiles` has no user UPDATE
  // policy — money columns live on the same row, so the RPC is the only path and
  // it can only touch the three preference columns.

  Future<Map<String, dynamic>?> getUserPreferences() async {
    try {
      final rows = await client.rpc('get_user_preferences');
      if (rows is List && rows.isNotEmpty) {
        return Map<String, dynamic>.from(rows.first as Map);
      }
      return null;
    } catch (e) {
      debugPrint('getUserPreferences failed: $e');
      return null;
    }
  }

  /// Saves any subset of the preferences. Nulls are left untouched server-side.
  ///
  /// [countryCode] is ISO 3166-1 alpha-2. Passing it also moves `location`, because
  /// the RPC derives residency from the country — 'IN' is india, anything else is
  /// outside_india. That is deliberate: residency decides the billing currency, so
  /// a country and an independent residency flag would be two copies of one fact
  /// and the day they disagreed someone in London would be billed in rupees. Do
  /// not try to set them separately.
  ///
  /// [state] follows the same null-means-leave-it rule as the rest, with one
  /// addition: an empty string clears the column, which is how the picker offers
  /// "not set".
  Future<Map<String, dynamic>?> saveUserPreferences({
    String? displayCurrency,
    List<String>? preferredMarkets,
    String? location,
    String? countryCode,
    String? state,
    bool completeOnboarding = false,
  }) async {
    try {
      final rows = await client.rpc('save_user_preferences', params: {
        'p_display_currency': displayCurrency,
        'p_preferred_markets': preferredMarkets,
        'p_location': location,
        'p_country_code': countryCode,
        'p_state': state,
        'p_complete_onboarding': completeOnboarding,
      });
      if (rows is List && rows.isNotEmpty) {
        return Map<String, dynamic>.from(rows.first as Map);
      }
      return null;
    } catch (e) {
      debugPrint('saveUserPreferences failed: $e');
      return null;
    }
  }

  // ── Blog (admin authoring; the site renders these server-side) ─────────────

  /// Every post, drafts included. Admin-only by RLS — a non-admin sees only
  /// published rows through the same call, which is harmless.
  Future<List<Map<String, dynamic>>> listBlogPosts() async {
    try {
      final rows = await client
          .from('blog_posts')
          .select('id, slug, title, excerpt, body_markdown, cover_url, published_at')
          // Removed from the app by an admin; the website still serves it.
          .eq('hidden_in_app', false)
          .order('created_at', ascending: false);
      return (rows as List)
          .map((r) => Map<String, dynamic>.from(r as Map))
          .toList();
    } catch (e) {
      debugPrint('listBlogPosts failed: $e');
      return const [];
    }
  }

  /// Creates or updates a post. Returns null on success, or a message to show.
  ///
  /// `published_at` is only set when publishing and only if it was not already
  /// set, so re-saving a live post does not move its publication date — that date
  /// is in the page's structured data and shifting it re-dates the article for
  /// search engines.
  Future<String?> saveBlogPost({
    String? id,
    required String slug,
    required String title,
    required String bodyMarkdown,
    String? excerpt,
    String? coverUrl,
    required bool publish,
  }) async {
    try {
      final row = <String, dynamic>{
        'slug': slug,
        'title': title,
        'body_markdown': bodyMarkdown,
        'excerpt': (excerpt == null || excerpt.trim().isEmpty)
            ? null
            : excerpt.trim(),
        'cover_url': coverUrl,
      };
      if (id == null) {
        row['published_at'] =
            publish ? DateTime.now().toUtc().toIso8601String() : null;
        row['author_id'] = currentUser?.id;
        await client.from('blog_posts').insert(row);
      } else {
        if (!publish) {
          row['published_at'] = null;
        } else {
          final existing = await client
              .from('blog_posts')
              .select('published_at')
              .eq('id', id)
              .maybeSingle();
          final already = (existing as Map?)?['published_at'];
          row['published_at'] =
              already ?? DateTime.now().toUtc().toIso8601String();
        }
        await client.from('blog_posts').update(row).eq('id', id);
      }
      return null;
    } catch (e) {
      final message = e is PostgrestException ? e.message : '$e';
      // The one failure worth naming, because it is the one an author will
      // actually hit and can fix themselves.
      if (message.contains('blog_posts_slug_key') ||
          message.contains('duplicate key')) {
        return 'That slug is already taken. Pick another.';
      }
      debugPrint('saveBlogPost failed: $e');
      return 'That post could not be saved.';
    }
  }

  /// Hides a post from the app. The website keeps serving it, because those
  /// pages earn search traffic. See 20261103000000_blog_posts_hide_in_app.sql.
  Future<bool> deleteBlogPost(String id) async {
    try {
      await client.from('blog_posts').update({'hidden_in_app': true}).eq('id', id);
      return true;
    } catch (e) {
      debugPrint('deleteBlogPost failed: $e');
      return false;
    }
  }

  /// Uploads a blog image and returns its PUBLIC url.
  ///
  /// Public, not signed: this url ends up in an `<img>` on a crawled page and in
  /// og:image, neither of which can refresh an expiring link.
  Future<String?> uploadBlogImage({
    required Uint8List bytes,
    required String extension,
  }) async {
    try {
      final path =
          'covers/${DateTime.now().millisecondsSinceEpoch}_${bytes.length}.$extension';
      await client.storage.from('blog-media').uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(
              contentType: extension == 'png'
                  ? 'image/png'
                  : extension == 'webp'
                      ? 'image/webp'
                      : 'image/jpeg',
              upsert: false,
            ),
          );
      return client.storage.from('blog-media').getPublicUrl(path);
    } catch (e) {
      debugPrint('uploadBlogImage failed: $e');
      return null;
    }
  }

  /// Loads the exchange holiday calendar into [MarketHours].
  ///
  /// Read from the server rather than compiled in, so a holiday can be declared
  /// with no app release — which is the whole reason `market_holidays` is a table.
  /// Only future and recent dates are fetched; the list is small and this runs on
  /// every foreground alongside the flags refresh.
  ///
  /// On failure the existing set is left alone rather than cleared: an offline
  /// launch should keep yesterday's answer, not silently reopen a closed market.
  Future<void> refreshMarketHolidays() async {
    try {
      final rows = await client
          .from('market_holidays')
          .select('holiday_date')
          .eq('market', 'stock')
          .gte('holiday_date',
              DateTime.now().subtract(const Duration(days: 7)).toIso8601String())
          .limit(400);
      final dates = (rows as List)
          .map((r) => '${(r as Map)['holiday_date']}')
          // The column is a date, but PostgREST can hand it back with a time
          // component depending on the driver, so keep only YYYY-MM-DD.
          .map((s) => s.length >= 10 ? s.substring(0, 10) : s)
          .where((s) => s.length == 10)
          .toSet();
      MarketHours.indianHolidays = {
        ...MarketHours.defaultIndianHolidays,
        ...dates,
      };
    } catch (e) {
      debugPrint('refreshMarketHolidays failed: $e');
    }
    // Special sessions (Diwali Muhurat) ride the same refresh; kept on failure.
    try {
      final rows = await client
          .from('market_special_sessions')
          .select('name, opens_at, closes_at')
          .eq('market', 'stock')
          .gte('closes_at', DateTime.now().toUtc().toIso8601String());
      MarketHours.specialSessions = (rows as List)
          .map((r) => SpecialSession.fromRow(Map<String, dynamic>.from(r as Map)))
          .whereType<SpecialSession>()
          .toList();
    } catch (e) {
      debugPrint('refreshSpecialSessions failed: $e');
    }
  }

  /// Records which platform this session is running on, for the admin breakdown.
  ///
  /// Fire-and-forget on every launch: the RPC only touches the caller's own row,
  /// ignores values it does not recognise, and writes nothing when unchanged, so
  /// a future platform name can never stop the app from starting. Failure is
  /// logged and dropped — analytics must not block a launch.
  Future<void> recordPlatform(String platform) async {
    try {
      await client.rpc('record_platform', params: {'p_platform': platform});
    } catch (e) {
      debugPrint('recordPlatform failed: $e');
    }
  }

  /// Aggregate user counts for the admin analytics screen, as
  /// `(dimension, value, users)` rows. Admin-only, enforced inside the RPC.
  ///
  /// Returned long rather than grouped so a dimension added server-side needs no
  /// client change — the screen groups by `dimension` instead of naming them.
  Future<List<Map<String, dynamic>>> getAdminUserStats() async {
    try {
      final rows = await client.rpc('admin_user_stats');
      if (rows is List) {
        return rows.map((r) => Map<String, dynamic>.from(r as Map)).toList();
      }
      return const [];
    } catch (e) {
      debugPrint('getAdminUserStats failed: $e');
      return const [];
    }
  }

  /// Records that the signed-in user accepted the Terms and Privacy Policy.
  ///
  /// Goes through a validated RPC because client UPDATE on `profiles` is revoked
  /// (see migration 20260827000000 — clients could otherwise set their own
  /// is_admin / wallet_balance). The RPC derives the user from auth.uid(), so a
  /// caller cannot record consent for anyone else, and it is idempotent for a
  /// given version.
  ///
  /// Best-effort by design: the checkbox has already gated the UI, so a failure
  /// here must not strand a user who just created an account. It is logged and
  /// retried on the next sign-in rather than surfaced as a blocking error.
  Future<void> acceptTerms(String version) async {
    try {
      await client.rpc('accept_terms', params: {'p_version': version});
    } catch (e) {
      debugPrint('acceptTerms failed: $e');
    }
  }

  /// Streak and XP counters for the Challenges header.
  /// Settings → Notifications push switches (price, orders, league, news).
  /// No row yet means all on. Only phone pushes are affected; the inbox keeps
  /// every message (see 20261105020000_notification_preferences.sql).
  Future<Map<String, bool>> getNotificationPrefs() async {
    const all = {'price': true, 'orders': true, 'league': true, 'news': true};
    final user = currentUser;
    if (user == null) return all;
    final row = await client.from('notification_preferences').select('price, orders, league, news').eq('user_id', user.id).maybeSingle();
    if (row == null) return all;
    return {for (final k in all.keys) k: (row as Map)[k] != false};
  }

  /// Saves one switch; creates the row on first save.
  Future<void> setNotificationPref(String key, bool on) async {
    final user = currentUser;
    if (user == null) return;
    await client.from('notification_preferences').upsert(
      {'user_id': user.id, key: on, 'updated_at': DateTime.now().toUtc().toIso8601String()},
      onConflict: 'user_id',
    );
  }

  Future<Map<String, int>> getGamificationStats() async {
    final user = currentUser;
    if (user == null) return const {'total_xp': 0, 'login_streak': 0, 'longest_login_streak': 0};
    try {
      final row = await client
          .from('profiles')
          .select('total_xp, login_streak, longest_login_streak')
          .eq('id', user.id)
          .maybeSingle();
      if (row == null) return const {'total_xp': 0, 'login_streak': 0, 'longest_login_streak': 0};
      final map = Map<String, dynamic>.from(row as Map);
      int asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
      return {
        'total_xp': asInt(map['total_xp']),
        'login_streak': asInt(map['login_streak']),
        'longest_login_streak': asInt(map['longest_login_streak']),
      };
    } catch (e) {
      debugPrint('getGamificationStats failed: $e');
      return const {'total_xp': 0, 'login_streak': 0, 'longest_login_streak': 0};
    }
  }

  Future<void> sendCustomNotification({
    required String email,
    required String title,
    required String body,
    String? imageUrl,
    String? ctaLabel,
    String? ctaRoute,
    String? ctaUrl,
  }) async {
    final profile = await client
        .from('profiles')
        .select('id')
        .eq('email', email.trim().toLowerCase())
        .maybeSingle();

    if (profile == null) {
      throw Exception('No account found with email $email');
    }

    final targetUserId = profile['id'] as String;

    await client.from('notifications').insert({
      'user_id': targetUserId,
      'title': title,
      'body': body,
      'is_read': false,
      'action_type': 'custom',
      'action_data': ?_notificationActionData(imageUrl, ctaLabel, ctaRoute, ctaUrl),
    });
  }

  /// Builds `action_data`, or null when there is nothing to attach.
  ///
  /// Returns null rather than `{}` so a plain notification stores a NULL column
  /// exactly as before — an empty object would read as "has an action" to anything
  /// checking for presence rather than contents.
  ///
  /// The label is dropped unless a destination came with it: `ctaLabel()` in
  /// notifications_screen.dart already refuses to draw a button without one, so
  /// storing a lone label would just be a row that promises something it cannot do.
  static Map<String, dynamic>? _notificationActionData(
    String? imageUrl,
    String? ctaLabel,
    String? ctaRoute,
    String? ctaUrl,
  ) {
    final label = ctaLabel?.trim();
    final route = ctaRoute?.trim();
    final url = ctaUrl?.trim();
    final hasDestination =
        (route != null && route.isNotEmpty) || (url != null && url.isNotEmpty);
    final data = <String, dynamic>{
      if (imageUrl != null && imageUrl.isNotEmpty) 'image_url': imageUrl,
      if (label != null && label.isNotEmpty && hasDestination) ...{
        'cta_label': label,
        if (route != null && route.isNotEmpty) 'cta_route': route,
        if (url != null && url.isNotEmpty) 'cta_url': url,
      },
    };
    return data.isEmpty ? null : data;
  }

  Future<void> sendBroadcastNotification({
    required String title,
    required String body,
    String? imageUrl,
    String? ctaLabel,
    String? ctaRoute,
    String? ctaUrl,
  }) async {
    final profiles = await client.from('profiles').select('id');
    final list = profiles as List<dynamic>;
    if (list.isEmpty) return;

    final actionData =
        _notificationActionData(imageUrl, ctaLabel, ctaRoute, ctaUrl);

    final inserts = list.map((profile) {
      final userId = profile['id'] as String;
      return {
        'user_id': userId,
        'title': title,
        'body': body,
        'is_read': false,
        'action_type': 'broadcast',
        'action_data': ?actionData,
      };
    }).toList();

    for (var i = 0; i < inserts.length; i += 100) {
      final chunk = inserts.sublist(i, i + 100 > inserts.length ? inserts.length : i + 100);
      await client.from('notifications').insert(chunk);
    }
  }

  // --- COMMUNITY WISHLIST METHODS ---

  Future<void> submitFeatureRequest({
    required String title,
    required String description,
    String? imageUrl,
  }) async {
    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');
    await client.from('feature_requests').insert({
      'user_id': user.id,
      'title': title,
      'description': description,
      'image_url': imageUrl,
    });
  }

  Future<List<Map<String, dynamic>>> getFeatureRequests({
    String sortBy = 'trending',
    bool includeReported = false,
  }) async {
    final user = currentUser;
    if (user == null) return [];

    List<dynamic> rows;
    if (sortBy == 'trending') {
      final response = await client.rpc('get_trending_features');
      rows = response as List<dynamic>;
    } else {
      final query = client.from('feature_requests').select('*');
      if (sortBy == 'top') {
        final response = await query;
        rows = response as List<dynamic>;
      } else {
        // 'new'
        final response = await query.order('created_at', ascending: false);
        rows = response as List<dynamic>;
      }
    }

    List<Map<String, dynamic>> results = rows.map((row) {
      return Map<String, dynamic>.from(row as Map);
    }).toList();

    // Fetch upvotes for current user
    final userUpvotes = await client
        .from('feature_upvotes')
        .select('feature_id')
        .eq('user_id', user.id);
    final upvotedIds = (userUpvotes as List<dynamic>)
        .map((e) => e['feature_id'] as String)
        .toSet();

    // Fetch all upvote counts in case of non-trending sort
    Map<String, int> upvoteCounts = {};
    Map<String, int> reportCounts = {};
    
    final allUpvotes = await client.from('feature_upvotes').select('feature_id');
    for (var u in (allUpvotes as List<dynamic>)) {
      final fid = u['feature_id'] as String;
      upvoteCounts[fid] = (upvoteCounts[fid] ?? 0) + 1;
    }
    final allReports = await client.from('feature_reports').select('feature_id');
    for (var r in (allReports as List<dynamic>)) {
      final fid = r['feature_id'] as String;
      reportCounts[fid] = (reportCounts[fid] ?? 0) + 1;
    }

    List<Map<String, dynamic>> finalResults = [];
    for (var r in results) {
      final id = r['id'] as String;
      final upvotesCount = sortBy == 'trending' 
          ? (r['upvotes_count'] as num?)?.toInt() ?? 0
          : (upvoteCounts[id] ?? 0);
      
      final reportsCount = reportCounts[id] ?? 0;

      // Filter out reported requests if we are a regular user (not admin) and not includeReported
      final isOwner = r['user_id'] == user.id;
      final isModerated = r['is_moderated'] == true;
      
      // We will check if the user is admin. We can get this from user.isAdmin or by checking profile is_admin
      final profile = await getUserProfile();
      final isAdmin = profile?.isAdmin ?? false;

      if (!includeReported && reportsCount >= 3 && !isOwner && !isModerated && !isAdmin) {
        // Skip reported posts from public view
        continue;
      }

      finalResults.add({
        ...r,
        'upvotes_count': upvotesCount,
        'reports_count': reportsCount,
        'user_upvoted': upvotedIds.contains(id),
      });
    }

    if (sortBy == 'top') {
      finalResults.sort((a, b) {
        final cmp = (b['upvotes_count'] as int).compareTo(a['upvotes_count'] as int);
        if (cmp != 0) return cmp;
        return DateTime.parse(b['created_at'] as String)
            .compareTo(DateTime.parse(a['created_at'] as String));
      });
    }

    return finalResults;
  }

  Future<List<Map<String, dynamic>>> searchSimilarFeatures(String query) async {
    try {
      final response = await client.rpc('search_similar_features', params: {
        'search_title': query,
        'similarity_threshold': 0.35,
      });
      return (response as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (e) {
      return [];
    }
  }

  Future<void> toggleUpvote(String featureId, bool isUpvoted) async {
    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');

    if (isUpvoted) {
      await client.from('feature_upvotes').insert({
        'feature_id': featureId,
        'user_id': user.id,
      });
    } else {
      await client.from('feature_upvotes').delete().match({
        'feature_id': featureId,
        'user_id': user.id,
      });
    }
  }

  Future<void> reportFeatureRequest(String featureId) async {
    final user = currentUser;
    if (user == null) throw Exception('No authenticated user');
    // Try insert report, ignore if already reported by this user (constraint error)
    try {
      await client.from('feature_reports').insert({
        'feature_id': featureId,
        'user_id': user.id,
      });
    } catch (e) {
      // already reported, safe to ignore
    }
  }

  Future<void> approveFeatureRequest(String featureId) async {
    await client.from('feature_requests').update({
      'is_moderated': true,
    }).eq('id', featureId);

    try {
      await client.from('feature_reports').delete().eq('feature_id', featureId);
    } catch (e) {
      // ignore
    }
  }

  Future<void> updateFeatureStatus(
    String featureId,
    String status, {
    String? releasedInVersion,
  }) async {
    await client.from('feature_requests').update({
      'status': status,
      'released_in_version': releasedInVersion,
    }).eq('id', featureId);
  }

  Future<void> deleteFeatureRequest(String featureId) async {
    await client.from('feature_requests').delete().eq('id', featureId);
  }

  // ── Weekly coach report and following traders (20261122100000) ──────────

  /// `{locked, tier, week, report}`; free accounts get tips without their text.
  Future<Map<String, dynamic>> getCoachReport() async {
    final res = await client.rpc('my_coach_report');
    return Map<String, dynamic>.from(res as Map);
  }

  /// Whether the signed-in user lets Pro members follow their trades.
  Future<bool> getShareTrades() async {
    final user = client.auth.currentUser;
    if (user == null) return false;
    final row = await client.from('profiles').select('share_trades').eq('id', user.id).maybeSingle();
    return row?['share_trades'] == true;
  }

  Future<void> setShareTrades(bool on) => client.rpc('set_share_trades', params: {'p_on': on});

  /// What anyone may see about a member; null when the account is gone. The
  /// fields are chosen by `public_profile()` (20261224000000).
  Future<Map<String, dynamic>?> getPublicProfile(String userId) async {
    final res = await client.rpc('public_profile', params: {'p_user': userId});
    return res == null ? null : Map<String, dynamic>.from(res as Map);
  }

  /// Saves your own name, bio and phone number; blank clears the last two. The
  /// server's refusals start with `profile: ` (20261225000000).
  Future<void> updateMyProfile({required String name, required String bio, required String phone}) =>
      client.rpc('update_my_profile', params: {'p_name': name, 'p_bio': bio, 'p_phone': phone});

  /// Admin only, checked on the server.
  Future<void> adminClearBio(String userId) => client.rpc('admin_clear_bio', params: {'p_user': userId});

  /// [reason] is 'photo', 'name', 'impersonation' or 'other'.
  Future<void> reportProfile(String userId, String reason) =>
      client.rpc('report_profile', params: {'p_user': userId, 'p_reason': reason});

  /// Admin only, checked on the server. [block] also stops them adding another.
  Future<void> adminRemoveAvatar(String userId, {required bool block}) async {
    final path = await client.rpc('admin_remove_avatar', params: {'p_user': userId, 'p_block': block}) as String?;
    // The profile no longer points at the file; deleting it kills old links too.
    if (path != null) await client.storage.from(AvatarStore.bucket).remove([path]);
  }

  /// Throws a PLAN_LIMIT error for free accounts; see [PlanLimitException.from].
  Future<void> followTrader(String traderId) => client.rpc('follow_trader', params: {'p_trader': traderId});

  Future<void> unfollowTrader(String traderId) => client.rpc('unfollow_trader', params: {'p_trader': traderId});

  Future<List<Map<String, dynamic>>> getFollowedTraders() async {
    final data = await client.rpc('followed_traders');
    return [for (final e in data as List<dynamic>) Map<String, dynamic>.from(e as Map)];
  }

  /// Recent trades of the people you follow (no quantities). Pro only.
  Future<List<Map<String, dynamic>>> getFollowedFeed({int limit = 50}) async {
    final data = await client.rpc('followed_feed', params: {'p_limit': limit});
    return [for (final e in data as List<dynamic>) Map<String, dynamic>.from(e as Map)];
  }
}
