import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/option_pricing.dart';

/// Loads each strike's volatility (`option_vols`, from the last NSE close) into
/// [OptionPricing] before options are priced.
///
/// Without it every option is priced at one flat volatility, which put a Wipro call
/// NSE closed at 23 paise on the ₹0.05 floor, where no move in the share showed.
class OptionVolService {
  OptionVolService._();

  /// The numbers change once a day, with NSE's file.
  static const _ttl = Duration(minutes: 30);

  /// How soon a failed read is tried again. Prices stay on the last good numbers.
  static const _retry = Duration(minutes: 1);

  static final Map<String, DateTime> _next = {};
  static final Map<String, Future<void>> _inFlight = {};

  /// Never throws, and gives up quickly: a price must not wait on this for long.
  static Future<void> ensure(Iterable<String> underlyings) =>
      Future.wait([for (final u in {for (final u in underlyings) OptionPricing.volKey(u)}) _ensure(u)]);

  static Future<void> _ensure(String u) {
    final next = _next[u];
    if (u.isEmpty || (next != null && DateTime.now().isBefore(next))) return Future.value();
    // The block body matters: `() => _inFlight.remove(u)` would hand whenComplete the
    // removed future, which is this future itself, so it waited on itself forever and
    // the first option chain after app start never stopped loading.
    return _inFlight[u] ??= _load(u).whenComplete(() {
      _inFlight.remove(u);
    });
  }

  static Future<void> _load(String u) async {
    try {
      final rows = await Supabase.instance.client
          .rpc('option_vols', params: {'p_underlying': u}).timeout(const Duration(seconds: 3));
      OptionPricing.setVols(u, [
        for (final r in rows as List<dynamic>)
          (expiry: r['e'] as String, strike: (r['k'] as num).toDouble(), vol: (r['v'] as num).toDouble()),
      ]);
      _next[u] = DateTime.now().add(_ttl);
    } catch (e) {
      _next[u] = DateTime.now().add(_retry);
      debugPrint('option_vols $u: $e');
    }
  }
}
