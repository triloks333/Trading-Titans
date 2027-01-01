import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

/// Weekly Contests ("Titans Cup"): an opt-in tournament with its own contest
/// cash, separate from the main wallet. Server side lives in
/// supabase/migrations/20261212000000_weekly_contests.sql and the
/// contest-order edge function; every figure here is read from there.
///
/// The screen talks to [ContestApi] so tests can swap in a fake.
abstract class ContestApi {
  /// `contest_current()`: this week's contest, entrant count, the caller's entry
  /// (null until they join), whether they can join and why not.
  Future<Map<String, dynamic>> current();

  /// `contest_join()`. Throws with the server's message when joining is refused.
  Future<void> join(String contestId);

  /// `contest_board()`: ranked rows plus the caller's own row (rank null when
  /// not yet qualified). Pass a finished contest's id for its final standings.
  Future<List<Map<String, dynamic>>> board({String? contestId, int limit = 100});

  /// `contest_portfolio()`: cash, equity, positions and recent fills, or null
  /// when the caller has not joined.
  Future<Map<String, dynamic>?> portfolio({String? contestId});

  /// The caller's contest badges, newest first.
  Future<List<Map<String, dynamic>>> myBadges();

  /// One market order through the contest-order edge function. Throws with the
  /// server's message (market closed, not enough cash, 25% cap, ...).
  Future<Map<String, dynamic>> order({
    required String symbol,
    required String market,
    required String side,
    required num quantity,
  });
}

class ContestService implements ContestApi {
  ContestService({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;
  SupabaseClient get _db => _client ?? Supabase.instance.client;

  @override
  Future<Map<String, dynamic>> current() async {
    final data = await _db.rpc('contest_current');
    return Map<String, dynamic>.from(data as Map);
  }

  @override
  Future<void> join(String contestId) async {
    try {
      await _db.rpc('contest_join', params: {'p_contest_id': contestId});
    } on PostgrestException catch (e) {
      throw ContestException(e.message);
    }
  }

  @override
  Future<List<Map<String, dynamic>>> board({String? contestId, int limit = 100}) async {
    final data = await _db.rpc('contest_board', params: {'p_contest_id': contestId, 'p_limit': limit});
    return [for (final e in data as List<dynamic>) Map<String, dynamic>.from(e as Map)];
  }

  @override
  Future<Map<String, dynamic>?> portfolio({String? contestId}) async {
    final data = await _db.rpc('contest_portfolio', params: {'p_contest_id': contestId});
    return data == null ? null : Map<String, dynamic>.from(data as Map);
  }

  @override
  Future<List<Map<String, dynamic>>> myBadges() async {
    final data = await _db.rpc('contest_my_badges');
    return [for (final e in data as List<dynamic>) Map<String, dynamic>.from(e as Map)];
  }

  @override
  Future<Map<String, dynamic>> order({
    required String symbol,
    required String market,
    required String side,
    required num quantity,
  }) async {
    try {
      final res = await _db.functions.invoke('contest-order', body: {
        'symbol': symbol,
        'market': market,
        'side': side,
        'quantity': quantity,
      });
      final raw = res.data;
      final data = raw is Map
          ? Map<String, dynamic>.from(raw)
          : raw is String && raw.isNotEmpty
              ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
              : <String, dynamic>{};
      if (data['error'] != null) throw ContestException(data['error'].toString());
      return data;
    } on FunctionException catch (e) {
      throw ContestException(serverErrorMessage(e.details));
    }
  }
}

class ContestException implements Exception {
  const ContestException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The player-facing text from an edge-function error body.
String serverErrorMessage(Object? details) {
  const fallback = 'Order failed. Please try again.';
  if (details is Map && details['error'] != null) return details['error'].toString();
  if (details is String && details.isNotEmpty) {
    try {
      final parsed = jsonDecode(details);
      if (parsed is Map && parsed['error'] != null) return parsed['error'].toString();
    } catch (_) {}
    return details;
  }
  return fallback;
}

// ── Pure helpers (tested in test/contest_test.dart) ─────────────────────────

/// "2d 14h 08m" until [end]; "Ended" once it has passed.
String contestCountdown(DateTime end, [DateTime? now]) {
  final d = end.difference(now ?? DateTime.now());
  if (d.isNegative || d == Duration.zero) return 'Ended';
  return '${d.inDays}d ${(d.inHours % 24).toString().padLeft(2, '0')}h ${(d.inMinutes % 60).toString().padLeft(2, '0')}m';
}

/// The countdown line on the Home Cup card: time left to enter while entries
/// are open and the caller is not in yet, otherwise time left in the contest.
String cupCountdownLine(Map<String, dynamic> contest, {bool joined = false, DateTime? now}) {
  final t = now ?? DateTime.now();
  final closes = DateTime.tryParse(contest['join_closes_at']?.toString() ?? '');
  final ends = DateTime.tryParse(contest['ends_at']?.toString() ?? '');
  if (!joined && closes != null && closes.isAfter(t)) return 'Entries close in ${contestCountdown(closes, t)}';
  if (ends != null && ends.isAfter(t)) return 'Ends in ${contestCountdown(ends, t)}';
  return 'Ended';
}

/// "+1.94%" / "−0.28%".
String contestPct(num? v) {
  final x = (v ?? 0).toDouble();
  return '${x >= 0 ? '+' : '−'}${x.abs().toStringAsFixed(2)}%';
}

/// Why the Join button is not offered, in words.
String joinBlockedText(String? reason) => switch (reason) {
      'closed' => 'Entries closed on Thursday night. The next contest opens Monday.',
      'guest' => 'Create your account with an email to join contests.',
      'too_new' => 'New accounts can join 24 hours after sign-up.',
      'excluded' => "Team accounts can't enter the Cup. You're seeing it as a preview: the board and the rules work, joining and trading don't.",
      'signed_out' => 'Sign in to join the contest.',
      _ => '',
    };

/// What a player still needs before they are ranked.
String contestStandingText(Map<String, dynamic>? entry, {int minTrades = 3}) {
  if (entry == null) return 'Join to get ranked';
  if (entry['disqualified'] == true) return 'This entry was disqualified';
  final rank = (entry['rank'] as num?)?.toInt();
  final ranked = (entry['ranked_count'] as num?)?.toInt() ?? 0;
  final trades = (entry['trades'] as num?)?.toInt() ?? 0;
  if (rank == null) {
    final need = minTrades - trades;
    return need <= 0 ? 'Ranked after your next trade' : 'Make $need more trade${need == 1 ? '' : 's'} to get ranked';
  }
  if (rank == 1) return 'Top of the board';
  if (ranked >= 10) {
    final topPct = (rank / ranked * 100).ceil();
    return 'Rank $rank of $ranked · top $topPct%';
  }
  return 'Rank $rank of $ranked';
}

/// What the winner's prize is worth, or null in a week without one. [now] is the
/// leader's profit so far and null until someone is ranked.
({num? now})? cupPrize(Map<String, dynamic>? contest) =>
    contest?['winner_prize'] == true ? (now: contest?['prize_now'] as num?) : null;

/// Badge id to its label, icon name kept with the screen.
String badgeLabel(String? badge) => switch (badge) {
      'champion' => 'Champion',
      'runner_up' => 'Runner-up',
      'third' => 'Third place',
      'top10' => 'Top 10',
      'top10pct' => 'Top 10%',
      'finisher' => 'Finisher',
      _ => '',
    };

/// The most a player may hold of one symbol, in rupees.
double positionCap(Map<String, dynamic> contest) =>
    ((contest['starting_cash'] as num?)?.toDouble() ?? 1000000) *
    ((contest['max_position_pct'] as num?)?.toDouble() ?? 25) /
    100;

/// Cost of a buy including the contest fee, in rupees.
double buyCost(num price, num quantity, {int feeBps = 10}) {
  final total = price * quantity;
  return total + total * feeBps / 10000;
}
