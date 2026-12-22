import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/supabase_config.dart';
import '../core/whatif_math.dart';

/// One search result.
typedef WhatIfHit = ({String symbol, String name, String market, String? place});

/// Why a history or a search did not arrive, in words fit to show.
class WhatIfFailure implements Exception {
  const WhatIfFailure(this.message, {this.canRetry = true});

  static const offline = WhatIfFailure('Couldn\'t reach the server. Check your connection and try again.');
  static const server = WhatIfFailure('Something went wrong on our side. Try again in a minute.');

  final String message;

  /// False when trying again gives the same answer: the stock has no history.
  final bool canRetry;

  @override
  String toString() => message;
}

class WhatIfService {
  WhatIfService({http.Client? client}) : _client = client ?? http.Client();

  static final instance = WhatIfService();

  final http.Client _client;
  final Map<String, ({DateTime at, WhatIfSeries series})> _cache = {};

  /// Daily history of [symbol] in the [home] currency. Kept for an hour, so
  /// going back to a stock is instant.
  Future<WhatIfSeries> series(String symbol, String market, String home) async {
    final key = '$market|$symbol|$home', hit = _cache[key];
    if (hit != null && DateTime.now().difference(hit.at).inMinutes < 60) return hit.series;
    final body = await _post({'action': 'series', 'symbol': symbol, 'market': market, 'home': home});
    try {
      final series = WhatIfSeries.fromJson(body as Map<String, dynamic>);
      if (_cache.length >= 20) _cache.remove(_cache.keys.first);
      _cache[key] = (at: DateTime.now(), series: series);
      return series;
    } catch (_) {
      throw WhatIfFailure.server;
    }
  }

  /// Stocks matching [query]; the best-known ones of [market] for an empty one.
  Future<List<WhatIfHit>> search(String query, String market) async {
    final body = await _post({'action': 'search', 'q': query, 'market': market});
    if (body is! List) throw WhatIfFailure.server;
    return [
      for (final h in body)
        (
          symbol: h['symbol'] as String,
          name: h['name'] as String? ?? '',
          market: h['market'] as String? ?? market,
          place: h['place'] as String?,
        ),
    ];
  }

  Future<Object?> _post(Map<String, Object> body) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse('${supabaseUrl.replaceFirst(RegExp(r'/$'), '')}/functions/v1/whatif'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $supabaseAnonKey', 'apikey': supabaseAnonKey},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw WhatIfFailure.offline;
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw WhatIfFailure.server;
    }
    if (res.statusCode == 200) return json;
    if (json is Map && json['error'] is String) {
      throw WhatIfFailure(json['error'] as String, canRetry: json['code'] != 'no_history');
    }
    throw WhatIfFailure.server;
  }
}
