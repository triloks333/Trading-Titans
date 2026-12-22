import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// How the signed-in user stands with someone else. Mirrors `friend_status()`.
enum FriendStatus {
  self,
  none,

  /// I asked them. A declined request also reads as this, on purpose.
  requested,

  /// They asked me.
  incoming,
  friends,

  /// I blocked them.
  blocked;

  static FriendStatus parse(Object? raw) =>
      FriendStatus.values.where((s) => s.name == raw).firstOrNull ?? FriendStatus.none;
}

/// A person on the Friends screen or in people search.
class FriendPerson {
  const FriendPerson({
    required this.id,
    required this.name,
    this.tier = 'free',
    this.isAdmin = false,
    this.status = FriendStatus.none,
  });

  final String id;
  final String name;
  final String tier;
  final bool isAdmin;
  final FriendStatus status;

  static FriendPerson fromRow(Map<String, dynamic> row) {
    final name = (row['name'] as String? ?? '').trim();
    return FriendPerson(
      id: '${row['user_id']}',
      name: name.isEmpty ? 'Titan' : name,
      tier: row['tier'] as String? ?? 'free',
      isAdmin: row['is_admin'] == true,
      status: row['status'] != null
          ? FriendStatus.parse(row['status'])
          : switch (row['kind']) {
              'friend' => FriendStatus.friends,
              'incoming' => FriendStatus.incoming,
              'outgoing' => FriendStatus.requested,
              'blocked' => FriendStatus.blocked,
              _ => FriendStatus.none,
            },
    );
  }
}

/// Everyone the Friends screen shows.
class FriendLists {
  const FriendLists({
    this.friends = const [],
    this.incoming = const [],
    this.outgoing = const [],
    this.blocked = const [],
    this.suggested = const [],
  });

  final List<FriendPerson> friends, incoming, outgoing, blocked, suggested;

  static FriendLists fromRows(List<Map<String, dynamic>> rows) {
    List<FriendPerson> of(String kind) =>
        [for (final r in rows) if (r['kind'] == kind) FriendPerson.fromRow(r)];
    return FriendLists(
      friends: of('friend'),
      incoming: of('incoming'),
      outgoing: of('outgoing'),
      blocked: of('blocked'),
      suggested: of('suggested'),
    );
  }
}

/// A refusal written for the user, such as "You can have up to 200 friends".
class FriendsException implements Exception {
  const FriendsException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Friend requests, blocking and people search.
///
/// Every rule lives in the database (`20261224000010_friends.sql`); this class
/// only calls it. Each action returns the new [FriendStatus], and [changes]
/// ticks after one so other open screens can refresh.
class FriendsService {
  FriendsService({SupabaseClient? client}) : _client = client;
  static FriendsService instance = FriendsService();

  final SupabaseClient? _client;
  SupabaseClient get _db => _client ?? Supabase.instance.client;

  final ValueNotifier<int> changes = ValueNotifier(0);

  /// The people I blocked, kept so Titans Room can hide them.
  Set<String> blockedIds = const {};

  /// My friends, as of the last [lists] call.
  Set<String> friendIds = const {};

  Future<T> _call<T>(String fn, Map<String, dynamic>? params, T Function(Object? raw) read) async {
    try {
      return read(await _db.rpc(fn, params: params));
    } catch (e) {
      throw FriendsException(readableFailure(e));
    }
  }

  Future<FriendStatus> _act(String fn, Map<String, dynamic> params) async {
    final status = await _call(fn, params, FriendStatus.parse);
    changes.value++;
    return status;
  }

  static List<Map<String, dynamic>> _rows(Object? raw) =>
      [for (final r in (raw as List? ?? const [])) Map<String, dynamic>.from(r as Map)];

  Future<FriendStatus> status(String userId) => _call('friend_status', {'p_user': userId}, FriendStatus.parse);

  Future<FriendStatus> sendRequest(String userId) => _act('send_friend_request', {'p_user': userId});

  Future<FriendStatus> respond(String userId, {required bool accept}) =>
      _act('respond_friend_request', {'p_user': userId, 'p_accept': accept});

  /// Unfriends, or takes back a request I sent.
  Future<FriendStatus> remove(String userId) => _act('remove_friend', {'p_user': userId});

  Future<FriendStatus> block(String userId) async {
    final status = await _act('block_user', {'p_user': userId});
    blockedIds = {...blockedIds, userId};
    return status;
  }

  Future<FriendStatus> unblock(String userId) async {
    final status = await _act('unblock_user', {'p_user': userId});
    blockedIds = {...blockedIds}..remove(userId);
    return status;
  }

  Future<FriendLists> lists() async {
    final lists = await _call('my_friend_lists', null, (raw) => FriendLists.fromRows(_rows(raw)));
    blockedIds = {for (final p in lists.blocked) p.id};
    friendIds = {for (final p in lists.friends) p.id};
    return lists;
  }

  /// By name, or by exact referral code. Fewer than two letters finds nobody.
  Future<List<FriendPerson>> search(String query) async {
    if (query.trim().length < 2) return const [];
    return _call('search_people', {'p_query': query.trim()},
        (raw) => [for (final r in _rows(raw)) FriendPerson.fromRow(r)]);
  }

  /// The server marks text meant for people with 'friends: '. Anything else
  /// (a constraint name, a permission error) gets generic copy.
  static String readableFailure(Object error) {
    final raw = error is PostgrestException ? error.message : '$error';
    final at = raw.indexOf('friends: ');
    final message = at == -1 ? '' : raw.substring(at + 'friends: '.length).trim();
    if (message.isEmpty) return 'That didn\'t work. Please try again.';
    return message[0].toUpperCase() + message.substring(1);
  }
}
