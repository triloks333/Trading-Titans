import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_archive.dart';
import 'chat_saver.dart';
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

/// One message in a friend or group chat, as `friend_chat_feed()` returns it.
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
    this.isBroadcast = false,
    this.mentions = const [],
    this.onlyOnPhone = false,
  });

  final String id;
  final String userId;

  /// 'text' | 'image' | 'voice' | 'system' (a line such as "Asha left"). A string so a newer kind cannot break parsing.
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

  /// Of the [friendCount] people who got my message, how many have read it.
  final int readCount;
  final int friendCount;

  /// Sent to all of the author's friends, which is how 2.1.5 sent everything.
  final bool isBroadcast;

  /// Who was tagged. On a system line: who was added, removed or made admin.
  final List<({String id, String name})> mentions;

  /// Too old for the server, which keeps 30 days; shown from this phone's copy.
  final bool onlyOnPhone;

  bool get isImage => kind == 'image';
  bool get isVoice => kind == 'voice';
  bool get isSystem => kind == 'system';

  /// "Asha added Ravi", for a system line. [me] reads as "you".
  String systemText(String? me) {
    String who(String id, String name) => id == me ? 'you' : name;
    final by = userId == me ? 'You' : authorName;
    final people = [for (final p in mentions) who(p.id, p.name)].join(', ');
    final what = body ?? '';
    if (what.startsWith('renamed:')) return '$by named the group "${what.substring('renamed:'.length)}"';
    return switch (what) {
      'created' => '$by created the group',
      'added' => '$by added ${people.isEmpty ? 'someone' : people}',
      'removed' => '$by removed ${people.isEmpty ? 'someone' : people}',
      'left' => '$by left',
      'admin' => '$by made ${people.isEmpty ? 'someone' : people} a group admin',
      _ => 'Update the app to see this',
    };
  }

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
        isBroadcast: row['is_broadcast'] == true,
        mentions: _people(row['mentions']),
        onlyOnPhone: row[ChatArchive.onlyOnPhone] == true,
      );

  static List<({String id, String name})> _people(Object? raw) =>
      [for (final p in (raw as List? ?? const [])) (id: '${(p as Map)['user_id']}', name: _name(p['name']))];
}

/// A chat on the friends chat page: one friend, or a group.
class FriendChat {
  const FriendChat({
    required this.id,
    required this.name,
    this.isGroup = false,
    this.otherUserId,
    this.memberCount = 2,
    this.amAdmin = false,
    this.mutedUntil,
    this.unread = 0,
    this.tagged = false,
    this.last,
    this.lastAt,
  });

  final String id;

  /// The friend's name, or the group's.
  final String name;
  final bool isGroup;

  /// The friend, in a one-to-one chat.
  final String? otherUserId;
  final int memberCount;

  /// Whether I run this group.
  final bool amAdmin;
  final DateTime? mutedUntil;
  final int unread;

  /// Whether an unread message tags me.
  final bool tagged;

  /// The newest message, with only what a preview needs.
  final FriendMessage? last;
  final DateTime? lastAt;

  bool get isMuted => mutedUntil != null;

  /// The line under the name.
  String preview(String? me) {
    final m = last;
    if (m == null) return isGroup ? '$memberCount people' : 'Say hello';
    if (m.isSystem) return m.systemText(me);
    final by = m.userId == me ? 'You: ' : isGroup ? '${m.authorName.split(' ').first}: ' : '';
    return '$by${m.snippet}';
  }

  static FriendChat fromRow(Map<String, dynamic> row) => FriendChat(
        id: '${row['id']}',
        name: FriendMessage._name(row['name']),
        isGroup: row['kind'] == 'group',
        otherUserId: row['other_user_id'] as String?,
        memberCount: (row['member_count'] as num?)?.toInt() ?? 0,
        amAdmin: row['am_admin'] == true,
        mutedUntil: FriendMessage._time(row['muted_until']),
        unread: (row['unread'] as num?)?.toInt() ?? 0,
        tagged: row['tagged'] == true,
        lastAt: FriendMessage._time(row['last_at']),
        last: row['last_id'] == null
            ? null
            : FriendMessage(
                id: '${row['last_id']}',
                userId: '${row['last_user_id']}',
                kind: '${row['last_kind']}',
                createdAt: FriendMessage._time(row['last_at']) ?? DateTime.now(),
                body: row['last_body'] as String?,
                isDeleted: row['last_deleted'] == true,
                authorName: FriendMessage._name(row['last_author_name']),
                mentions: FriendMessage._people(row['last_mentions']),
              ),
      );
}

/// Someone in a chat.
typedef ChatPerson = ({String id, String name, String tier, bool isAppAdmin, bool isGroupAdmin});

class FriendChatSummary {
  const FriendChatSummary({this.friends = 0, this.unread = 0, this.requests = 0});
  final int friends;

  /// Chats with something new.
  final int unread;
  final int requests;
}

/// One-to-one chats with friends, and groups.
///
/// The rules live in the database (`20261225000010_friend_chats_and_word_rules.sql`).
/// Failures come back as [FriendsException] with text written for the user.
class FriendChatService {
  FriendChatService._();
  static final FriendChatService instance = FriendChatService._();

  static const String bucket = 'friend-media';
  static const int pageSize = 50;
  static const Duration maxVoice = Duration(minutes: 5);
  static const List<String> emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '🚀'];

  /// True while the list of chats is on screen; it shows new messages itself.
  static bool isListOpen = false;

  /// The chat on screen, so its alerts are not shown twice.
  static String? openChatId;

  /// Chats with something new plus waiting friend requests, for badges.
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

  /// Groups first, then friends, newest first.
  /// [previews] also looks up the last line of a quiet chat in this phone's copy.
  Future<List<FriendChat>> chats({bool previews = false}) async => [
        for (final r in await chatRows())
          FriendChat.fromRow(previews && r['last_id'] == null ? {...r, ...await _savedLast('${r['id']}')} : r),
      ];

  Future<List<ChatRow>> chatRows() async => _rows(await _rpc('my_friend_chats'));

  /// The preview of a chat that has been quiet for so long that only this phone
  /// has its last message.
  Future<ChatRow> _savedLast(String chatId) async {
    final uid = _uid;
    final m = uid == null ? null : await ChatArchive.instance.newest(uid, chatId);
    return m == null
        ? const {}
        : {
            'last_id': m['id'],
            'last_kind': m['kind'],
            'last_body': m['body'],
            'last_at': m['created_at'],
            'last_deleted': m['is_deleted'],
            'last_user_id': m['user_id'],
            'last_author_name': m['author_name'],
            'last_mentions': m['mentions'],
          };
  }

  /// Null when I am not in it any more.
  Future<FriendChat?> chat(String id) async => (await chats()).where((c) => c.id == id).firstOrNull;

  /// The one-to-one chat with a friend.
  Future<FriendChat?> chatWith(String userId) async =>
      (await chats()).where((c) => c.otherUserId == userId).firstOrNull;

  /// The chat an alert is about. A push carries the message and its author, not
  /// the chat.
  Future<String?> chatIdFor(Map<String, dynamic>? data) async {
    final known = data?['chat_id'];
    if (known is String && known.isNotEmpty) return known;
    final message = data?['message_id'], author = data?['author_id'];
    try {
      if (message is String && message.isNotEmpty) {
        final row = await _db.from('friend_messages').select('chat_id').eq('id', message).maybeSingle();
        final chat = row?['chat_id'];
        if (chat is String) return chat;
      }
      if (author is String && author.isNotEmpty) return (await chatWith(author))?.id;
    } catch (e) {
      debugPrint('FriendChatService.chatIdFor failed: $e');
    }
    return null;
  }

  String? get _uid => _db.auth.currentUser?.id;

  /// One page straight from the server, newest first.
  Future<List<ChatRow>> rows(String chatId, {DateTime? before}) async => _rows(await _rpc('friend_chat_feed', {
        'p_chat': chatId,
        'p_before': ?before?.toUtc().toIso8601String(),
        'p_limit': pageSize,
      }));

  /// Puts what the server sent into this phone's copy.
  Future<List<ChatRow>> _save(String? uid, String chatId, List<ChatRow> rows) async {
    if (uid == null) return rows;
    final saved = await ChatArchive.instance.save(uid, chatId, rows);
    ChatSaver.instance.mediaSoon(uid, saved);
    return saved;
  }

  /// The newest messages, newest first.
  Future<List<FriendMessage>> feed(String chatId) async {
    final uid = _uid;
    return [for (final r in await _save(uid, chatId, await rows(chatId))) FriendMessage.fromRow(r)];
  }

  /// One page, newest first: from the server, then from this phone's copy once the
  /// server has nothing older.
  Future<({List<FriendMessage> messages, bool more})> page(String chatId, {DateTime? before}) async {
    final uid = _uid;
    var found = await _save(uid, chatId, await rows(chatId, before: before));
    var more = found.length == pageSize;
    if (!more && uid != null) {
      final end = DateTime.tryParse('${found.lastOrNull?['created_at']}') ?? before ?? DateTime.now();
      final saved = await ChatArchive.instance.older(uid, chatId, before: end, limit: pageSize);
      more = saved.length == pageSize;
      found = [...found, ...saved];
    }
    return (messages: [for (final r in found) FriendMessage.fromRow(r)], more: more);
  }

  /// Drops a message only this phone still has.
  Future<void> forget(String chatId, String id) async {
    final uid = _uid;
    if (uid != null) await ChatArchive.instance.forget(uid, chatId, id);
  }

  /// Null when it is gone, or not for this chat.
  Future<FriendMessage?> fetchOne(String chatId, String id) async {
    final uid = _uid;
    final rows = await _save(uid, chatId, _rows(await _rpc('friend_chat_feed', {'p_chat': chatId, 'p_id': id})));
    return rows.isEmpty ? null : FriendMessage.fromRow(rows.first);
  }

  /// Everyone in a chat, me first.
  Future<List<ChatPerson>> people(String chatId) async => [
        for (final r in _rows(await _rpc('friend_chat_people', {'p_chat': chatId})))
          (
            id: '${r['user_id']}',
            name: FriendMessage._name(r['name']),
            tier: r['tier'] as String? ?? 'free',
            isAppAdmin: r['is_admin'] == true,
            isGroupAdmin: r['is_group_admin'] == true,
          ),
      ];

  // Groups. Only its admins may change one; anyone may leave.
  Future<String> createGroup(String name, List<String> userIds) async =>
      '${await _rpc('create_friend_group', {'p_name': name.trim(), 'p_users': userIds})}';
  Future<void> addToGroup(String chatId, List<String> userIds) =>
      _rpc('add_to_friend_group', {'p_chat': chatId, 'p_users': userIds});
  Future<void> renameGroup(String chatId, String name) =>
      _rpc('rename_friend_group', {'p_chat': chatId, 'p_name': name.trim()});
  Future<void> makeGroupAdmin(String chatId, String userId) =>
      _rpc('make_friend_group_admin', {'p_chat': chatId, 'p_user': userId});
  Future<void> removeFromGroup(String chatId, String userId) =>
      _rpc('leave_friend_group', {'p_chat': chatId, 'p_user': userId});
  Future<void> leaveGroup(String chatId) => _rpc('leave_friend_group', {'p_chat': chatId});

  Future<FriendChatSummary> summary() async {
    final row = _rows(await _rpc('friend_chats_badge')).firstOrNull ?? const {};
    int n(String key) => (row[key] as num?)?.toInt() ?? 0;
    final s = FriendChatSummary(friends: n('friends'), unread: n('unread_chats'), requests: n('requests'));
    badge.value = s.unread + s.requests;
    return s;
  }

  /// [summary] for a badge: quiet when offline, signed out or a guest.
  Future<void> refreshBadge() async {
    try {
      await summary();
    } catch (_) {}
  }

  Future<String> _send(String chatId, Map<String, dynamic> params) async =>
      '${await _rpc('send_chat_message', {'p_chat': chatId, ...params})}';

  /// Each send returns the new message's id.
  Future<String> sendText(String chatId, String body, {String? replyToId, List<String> mentions = const []}) =>
      _send(chatId, {
        'p_kind': 'text',
        'p_body': body.trim(),
        'p_reply_to': ?replyToId,
        if (mentions.isNotEmpty) 'p_mentions': mentions,
      });

  Future<String> sendImage(String chatId, Uint8List bytes,
          {required String extension, String? caption, String? replyToId, List<String> mentions = const []}) async =>
      _send(chatId, {
        'p_kind': 'image',
        'p_media_path': await _upload(bytes, extension),
        'p_body': ?caption,
        'p_reply_to': ?replyToId,
        if (mentions.isNotEmpty) 'p_mentions': mentions,
      });

  Future<String> sendVoice(String chatId, Uint8List bytes, {required int durationMs, String? replyToId}) async =>
      _send(chatId, {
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

  /// The copy on this phone, or a signed link that works for an hour.
  Future<String?> mediaUrl(String path) async {
    final uid = _uid;
    final saved = uid == null ? null : await ChatArchive.instance.mediaFile(uid, bucket, path);
    return saved == null ? _signedUrl(path) : '$saved';
  }

  /// Kept, so scrolling does not ask again.
  Future<String?> _signedUrl(String path) {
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

  Future<void> markRead(String chatId, DateTime upto) async {
    try {
      await _rpc('mark_chat_read', {'p_chat': chatId, 'p_upto': upto.toUtc().toIso8601String()});
      await refreshBadge();
    } catch (_) {
      // The next message or visit marks it again.
    }
  }

  DateTime? _typedAt;

  /// Tells the chat I'm typing, at most every four seconds.
  void typing(String chatId) {
    final now = DateTime.now();
    if (_typedAt != null && now.difference(_typedAt!) < const Duration(seconds: 4)) return;
    _typedAt = now;
    unawaited(_rpc('chat_typing', {'p_chat': chatId}).then((_) {}, onError: (_) {}));
  }

  /// Null turns alerts back on.
  Future<DateTime?> mute(String chatId, Duration? d) async =>
      FriendMessage._time(await _rpc('set_chat_mute', {'p_chat': chatId, 'p_hours': d?.inHours}));

  /// New and changed messages in any of my chats, and people reading or typing.
  /// Row security decides what reaches this phone. A null chat means the message
  /// was sent to all of its author's friends. [name] keeps two screens apart.
  RealtimeChannel subscribe(
    String name, {
    required void Function(String messageId, String? chatId, String userId) onMessage,
    required void Function(String chatId, String userId, DateTime? typingAt) onState,
  }) =>
      _db
          .channel('friend-chats-$name')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'friend_messages',
            callback: (p) {
              final id = p.newRecord['id'];
              if (id != null) onMessage('$id', p.newRecord['chat_id'] as String?, '${p.newRecord['user_id']}');
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'friend_chat_members',
            callback: (p) {
              final chat = p.newRecord['chat_id'], user = p.newRecord['user_id'];
              if (chat != null) onState('$chat', '$user', FriendMessage._time(p.newRecord['typing_at']));
            },
          )
          .subscribe();
}
