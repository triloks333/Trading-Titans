import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_service.dart' show ChatMessage, ChatService;
import 'friends_service.dart';

/// One person's reaction to a message.
class FriendReaction {
  const FriendReaction({required this.userId, required this.name, required this.emoji});
  final String userId;
  final String name;
  final String emoji;
}

/// How far a message of mine has got.
enum ReadState { sent, readBySome, readByAll }

/// One message in Friends chat, as `friend_feed()` returns it.
class FriendMessage {
  const FriendMessage({
    required this.id,
    required this.userId,
    required this.kind,
    required this.createdAt,
    this.body,
    this.mediaPath,
    this.durationMs,
    this.editedAt,
    this.isDeleted = false,
    this.authorName = 'Titan',
    this.authorTier = 'free',
    this.authorIsAdmin = false,
    this.replyToId,
    this.replyAuthorName,
    this.replyBody,
    this.replyKind,
    this.reactions = const [],
    this.readCount = 0,
    this.friendCount = 0,
  });

  final String id;
  final String userId;

  /// 'text' | 'image' | 'voice'. A string so a newer kind cannot break parsing.
  final String kind;
  final DateTime createdAt;
  final String? body;
  final String? mediaPath;
  final int? durationMs;
  final DateTime? editedAt;
  final bool isDeleted;
  final String authorName;
  final String authorTier;
  final bool authorIsAdmin;

  /// The message this one answers. The other reply fields are null when it was
  /// deleted, or was written by someone who is not my friend.
  final String? replyToId;
  final String? replyAuthorName;
  final String? replyBody;
  final String? replyKind;

  final List<FriendReaction> reactions;

  /// Of the [friendCount] friends who got my message, how many have read it.
  final int readCount;
  final int friendCount;

  bool get isImage => kind == 'image';
  bool get isVoice => kind == 'voice';

  ReadState get readState => readCount <= 0
      ? ReadState.sent
      : readCount >= friendCount
          ? ReadState.readByAll
          : ReadState.readBySome;

  /// Text can be corrected for 15 minutes; the server enforces the same limit.
  bool get canEdit =>
      kind == 'text' && !isDeleted && DateTime.now().difference(createdAt) < const Duration(minutes: 15);

  String get snippet => isDeleted ? 'Message deleted' : ChatMessage.snippetFor(kind, body);

  String get replySnippet =>
      replyKind == null ? 'You can\'t see this message' : ChatMessage.snippetFor(replyKind!, replyBody);

  static DateTime? _time(Object? raw) => raw == null ? null : DateTime.tryParse('$raw')?.toLocal();

  static String _name(Object? raw) {
    final name = (raw as String? ?? '').trim();
    return name.isEmpty ? 'Titan' : name;
  }

  static FriendMessage fromRow(Map<String, dynamic> row) => FriendMessage(
        id: '${row['id']}',
        userId: '${row['user_id']}',
        kind: '${row['kind'] ?? 'text'}',
        createdAt: _time(row['created_at']) ?? DateTime.now(),
        body: row['body'] as String?,
        mediaPath: row['media_path'] as String?,
        durationMs: (row['duration_ms'] as num?)?.toInt(),
        editedAt: _time(row['edited_at']),
        isDeleted: row['is_deleted'] == true,
        authorName: _name(row['author_name']),
        authorTier: row['author_tier'] as String? ?? 'free',
        authorIsAdmin: row['author_is_admin'] == true,
        replyToId: row['reply_to_id'] as String?,
        replyAuthorName: row['reply_author_name'] as String?,
        replyBody: row['reply_body'] as String?,
        replyKind: row['reply_kind'] as String?,
        reactions: [
          for (final r in (row['reactions'] as List? ?? const []))
            FriendReaction(userId: '${(r as Map)['user_id']}', name: _name(r['name']), emoji: '${r['emoji']}'),
        ],
        readCount: (row['read_count'] as num?)?.toInt() ?? 0,
        friendCount: (row['friend_count'] as num?)?.toInt() ?? 0,
      );
}

class FriendChatSummary {
  const FriendChatSummary({this.friends = 0, this.unread = 0, this.requests = 0, this.mutedUntil});
  final int friends;
  final int unread;
  final int requests;
  final DateTime? mutedUntil;
}

/// Friends chat: everyone sees their own messages and their friends' messages.
///
/// The rules live in the database (`20261224000020_friends_chat.sql`). Failures
/// come back as [FriendsException] with text written for the user.
class FriendChatService {
  FriendChatService._();
  static final FriendChatService instance = FriendChatService._();

  static const String bucket = 'friend-media';
  static const int pageSize = 50;
  static const Duration maxVoice = Duration(minutes: 5);
  static const List<String> emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '🚀'];

  /// True while Friends chat is on screen, so its alerts are not shown twice.
  static bool isOpen = false;

  /// Unread messages plus waiting friend requests, for badges.
  final ValueNotifier<int> badge = ValueNotifier(0);

  SupabaseClient get _db => Supabase.instance.client;

  Future<Object?> _rpc(String fn, [Map<String, dynamic>? params]) async {
    try {
      return await _db.rpc(fn, params: params);
    } catch (e) {
      debugPrint('FriendChatService.$fn failed: $e');
      throw FriendsException(FriendsService.readableFailure(e));
    }
  }

  static List<Map<String, dynamic>> _rows(Object? raw) =>
      [for (final r in (raw as List? ?? const [])) Map<String, dynamic>.from(r as Map)];

  /// Newest first.
  Future<List<FriendMessage>> feed({DateTime? before}) async => [
        for (final r in _rows(await _rpc('friend_feed', {
          'p_before': ?before?.toUtc().toIso8601String(),
          'p_limit': pageSize,
        })))
          FriendMessage.fromRow(r),
      ];

  /// Null when it is gone, or not for me.
  Future<FriendMessage?> fetchOne(String id) async {
    final rows = _rows(await _rpc('friend_feed', {'p_id': id}));
    return rows.isEmpty ? null : FriendMessage.fromRow(rows.first);
  }

  Future<FriendChatSummary> summary() async {
    final row = _rows(await _rpc('friend_chat_summary')).firstOrNull ?? const {};
    int n(String key) => (row[key] as num?)?.toInt() ?? 0;
    final s = FriendChatSummary(
      friends: n('friends'),
      unread: n('unread'),
      requests: n('requests'),
      mutedUntil: FriendMessage._time(row['muted_until']),
    );
    badge.value = s.unread + s.requests;
    return s;
  }

  /// [summary] for a badge: quiet when offline, signed out or a guest.
  Future<void> refreshBadge() async {
    try {
      await summary();
    } catch (_) {}
  }

  Future<String> _send(Map<String, dynamic> params) async => '${await _rpc('send_friend_message', params)}';

  /// Each send returns the new message's id.
  Future<String> sendText(String body, {String? replyToId}) =>
      _send({'p_kind': 'text', 'p_body': body.trim(), 'p_reply_to': ?replyToId});

  Future<String> sendImage(Uint8List bytes, {required String extension, String? caption, String? replyToId}) async =>
      _send({
        'p_kind': 'image',
        'p_media_path': await _upload(bytes, extension),
        'p_body': ?caption,
        'p_reply_to': ?replyToId,
      });

  Future<String> sendVoice(Uint8List bytes, {required int durationMs, String? replyToId}) async => _send({
        'p_kind': 'voice',
        'p_media_path': await _upload(bytes, 'm4a'),
        'p_duration_ms': durationMs.clamp(1, maxVoice.inMilliseconds),
        'p_reply_to': ?replyToId,
      });

  Future<String> _upload(Uint8List bytes, String extension) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) throw const FriendsException('Sign in first.');
    if (bytes.length > 5 * 1024 * 1024) throw const FriendsException('That file is too big to send.');
    // The storage policy only allows the caller's own folder.
    final path = '$uid/${DateTime.now().microsecondsSinceEpoch}.$extension';
    try {
      await _db.storage.from(bucket).uploadBinary(path, bytes,
          fileOptions: FileOptions(contentType: ChatService.contentTypeFor(extension)));
      return path;
    } catch (e) {
      debugPrint('FriendChatService._upload failed: $e');
      throw const FriendsException('That could not be uploaded. Check your connection.');
    }
  }

  final Map<String, (DateTime, Future<String?>)> _urls = {};

  /// A signed link that works for an hour. Kept, so scrolling does not ask again.
  Future<String?> mediaUrl(String path) {
    final known = _urls[path];
    if (known != null && DateTime.now().difference(known.$1) < const Duration(minutes: 50)) return known.$2;
    final url = _db.storage.from(bucket).createSignedUrl(path, 3600).then<String?>((u) => u).catchError((Object e) {
      debugPrint('FriendChatService.mediaUrl failed: $e');
      _urls.remove(path);
      return null;
    });
    _urls[path] = (DateTime.now(), url);
    return url;
  }

  Future<void> edit(String id, String body) => _rpc('edit_friend_message', {'p_message': id, 'p_body': body});
  Future<void> delete(String id) => _rpc('delete_friend_message', {'p_message': id});
  Future<void> react(String id, String? emoji) => _rpc('react_friend_message', {'p_message': id, 'p_emoji': emoji});
  Future<void> report(String id, String reason) =>
      _rpc('report_friend_message', {'p_message': id, 'p_reason': reason});

  /// Who has read my message.
  Future<List<({String userId, String name, bool read})>> reads(String id) async => [
        for (final r in _rows(await _rpc('friend_message_reads', {'p_message': id})))
          (userId: '${r['user_id']}', name: FriendMessage._name(r['name']), read: r['has_read'] == true),
      ];

  Future<void> markRead(DateTime upto) async {
    try {
      await _rpc('mark_friend_chat_read', {'p_upto': upto.toUtc().toIso8601String()});
      await refreshBadge();
    } catch (_) {
      // The next message or visit marks it again.
    }
  }

  DateTime? _typedAt;

  /// Tells friends I'm typing, at most every four seconds.
  void typing() {
    final now = DateTime.now();
    if (_typedAt != null && now.difference(_typedAt!) < const Duration(seconds: 4)) return;
    _typedAt = now;
    unawaited(_rpc('friend_chat_typing').then((_) {}, onError: (_) {}));
  }

  /// Null turns alerts back on.
  Future<DateTime?> mute(Duration? d) async =>
      FriendMessage._time(await _rpc('mute_friend_chat', {'p_hours': d?.inHours}));

  /// New and changed messages, and friends reading or typing. Row security
  /// decides what reaches this phone.
  RealtimeChannel subscribe({
    required void Function(String messageId) onMessage,
    required void Function(String userId, DateTime? typingAt) onState,
  }) =>
      _db
          .channel('friends-chat')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'friend_messages',
            callback: (p) {
              final id = p.newRecord['id'];
              if (id != null) onMessage('$id');
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'friend_chat_state',
            callback: (p) {
              final id = p.newRecord['user_id'];
              if (id != null) onState('$id', FriendMessage._time(p.newRecord['typing_at']));
            },
          )
          .subscribe();
}
