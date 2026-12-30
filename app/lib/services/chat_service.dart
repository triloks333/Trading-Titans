import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_archive.dart';
import 'chat_saver.dart';

/// One message in the public room.
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.userId,
    required this.kind,
    required this.createdAt,
    this.body,
    this.mediaPath,
    this.durationMs,
    this.authorName,
    this.authorTier,
    this.authorIsAdmin = false,
    this.editedAt,
    this.actionRoute,
    this.replyToId,
    this.replyAuthorName,
    this.replyBody,
    this.replyKind,
    this.onlyOnPhone = false,
  });

  final String id;
  final String userId;

  /// 'text' | 'image' | 'voice'. Kept as a string rather than an enum because the
  /// server's CHECK constraint is the authority, and an unknown kind arriving from
  /// a newer client should render as unsupported rather than crash a parse.
  final String kind;
  final DateTime createdAt;
  final String? body;
  final String? mediaPath;
  final int? durationMs;
  final String? authorName;
  final String? authorTier;

  /// Wears the moderator tag in the room. Comes from `profiles.is_admin`, which is
  /// already true for exactly the three intended accounts, rather than a fourth
  /// hardcoded copy of the owner email list.
  final bool authorIsAdmin;

  /// Timestamp when the message was last edited by its author.
  final DateTime? editedAt;

  /// Optional in-app route tag (/top-up, /mentorship, etc.) attached to the message.
  final String? actionRoute;

  /// The message this one answers. The other reply fields are null when that
  /// message has since been removed.
  final String? replyToId;
  final String? replyAuthorName;
  final String? replyBody;
  final String? replyKind;

  /// Too old for the server, which keeps 30 days; shown from this phone's copy.
  final bool onlyOnPhone;

  /// Reads a row from `public.chat_feed`, which already carries the author's name
  /// and tier as flat columns.
  static ChatMessage fromRow(Map<String, dynamic> row) {
    return ChatMessage(
      id: '${row['id']}',
      userId: '${row['user_id']}',
      kind: '${row['kind'] ?? 'text'}',
      createdAt:
          DateTime.tryParse('${row['created_at']}')?.toLocal() ?? DateTime.now(),
      body: row['body'] as String?,
      mediaPath: row['media_path'] as String?,
      durationMs: row['duration_ms'] is num
          ? (row['duration_ms'] as num).toInt()
          : null,
      authorName: row['author_name'] as String?,
      authorTier: row['author_tier'] as String?,
      authorIsAdmin: row['author_is_admin'] == true,
      editedAt: row['edited_at'] != null
          ? DateTime.tryParse('${row['edited_at']}')?.toLocal()
          : null,
      actionRoute: row['action_route'] as String?,
      replyToId: row['reply_to_id'] as String?,
      replyAuthorName: row['reply_author_name'] as String?,
      replyBody: row['reply_body'] as String?,
      replyKind: row['reply_kind'] as String?,
      onlyOnPhone: row[ChatArchive.onlyOnPhone] == true,
    );
  }

  bool get isImage => kind == 'image';
  bool get isVoice => kind == 'voice';
  bool get isEdited => editedAt != null;
  bool get isReply => replyToId != null;

  /// One line standing in for this message, for the bar above the composer.
  String get snippet => snippetFor(kind, body);

  /// One line standing in for the message this one answers.
  String get replySnippet =>
      replyKind == null ? 'Message removed' : snippetFor(replyKind!, replyBody);

  static String snippetFor(String kind, String? body) {
    final text = (body ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isNotEmpty) return text;
    return switch (kind) { 'image' => 'Photo', 'voice' => 'Voice note', _ => 'Message' };
  }
}

/// Someone who can be @mentioned in the room.
class ChatTaggableUser {
  final String id;
  final String name;
  final bool isAdmin;

  const ChatTaggableUser({
    required this.id,
    required this.name,
    required this.isAdmin,
  });

  factory ChatTaggableUser.fromMap(Map<String, dynamic> map) {
    return ChatTaggableUser(
      id: '${map['id']}',
      name: '${map['name'] ?? 'Titan'}',
      isAdmin: map['is_admin'] == true,
    );
  }
}

/// Reads and writes the single public chat room.
///
/// Thin on purpose. Every rule that matters — links are admin only, guests cannot
/// post, mutes, the rate limit — is enforced by the `chat_before_insert` trigger in
/// the database, so this class does not re-implement any of it. It surfaces the
/// server's message instead, which means a rule added server-side starts being
/// explained to users without an app release.
class ChatService {
  ChatService._();
  static final ChatService instance = ChatService._();

  static const String bucket = 'chat-media';

  /// One page of history. The room is read oldest-last for display, so this
  /// fetches newest-first and reverses.
  static const int pageSize = 50;

  /// Track whether an admin or user is currently inside the chat room.
  /// Used to suppress redundant system tray notifications when actively chatting.
  static bool isChatRoomActive = false;

  static const String _kChatMutedUntilPref = 'chat_notifications_muted_until';

  /// Checks if chatroom notifications are currently muted on this device.
  static Future<bool> isChatMuted() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final val = prefs.getString(_kChatMutedUntilPref);
      if (val == null) return false;
      final until = DateTime.tryParse(val);
      if (until == null) return false;
      return DateTime.now().isBefore(until);
    } catch (_) {
      return false;
    }
  }

  /// Mutes chatroom notifications for the specified duration (e.g. 8 hours).
  static Future<void> muteNotificationsFor(Duration duration) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final until = DateTime.now().add(duration);
      await prefs.setString(_kChatMutedUntilPref, until.toIso8601String());
      unawaited(Supabase.instance.client.rpc('mute_chat', params: {
        'p_duration_hours': duration.inHours,
      }).catchError((_) {}));
    } catch (_) {}
  }

  /// Unmutes chatroom notifications.
  static Future<void> unmuteNotifications() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kChatMutedUntilPref);
      unawaited(Supabase.instance.client.rpc('unmute_chat').catchError((_) {}));
    } catch (_) {}
  }

  SupabaseClient get _db => Supabase.instance.client;

  /// Reads go through `public.chat_feed`, not `chat_messages`.
  static const String _columns =
      'id, user_id, kind, body, media_path, duration_ms, created_at, '
      'author_name, author_tier, author_is_admin, edited_at, action_route, '
      'reply_to_id, reply_author_name, reply_body, reply_kind';

  static const String _view = 'chat_feed';

  /// One page straight from the server, newest first. Throws when it cannot be read.
  Future<List<ChatRow>> rows({DateTime? before}) async {
    var query = _db.from(_view).select(_columns);
    if (before != null) {
      query = query.lt('created_at', before.toUtc().toIso8601String());
    }
    return query.order('created_at', ascending: false).limit(pageSize);
  }

  /// One page, newest first: from the server, then from this phone's copy once the
  /// server has nothing older. Null when the server could not be reached.
  Future<({List<ChatMessage> messages, bool more})?> page({DateTime? before}) async {
    final uid = _db.auth.currentUser?.id;
    try {
      var found = await rows(before: before);
      var more = found.length == pageSize;
      if (uid != null) {
        found = await ChatArchive.instance.save(uid, ChatArchive.room, found);
        ChatSaver.instance.mediaSoon(uid, found);
        if (!more) {
          final end = DateTime.tryParse('${found.lastOrNull?['created_at']}') ?? before ?? DateTime.now();
          final saved = await ChatArchive.instance.older(uid, ChatArchive.room, before: end, limit: pageSize);
          more = saved.length == pageSize;
          found = [...found, ...saved];
        }
      }
      return (messages: [for (final r in found) ChatMessage.fromRow(r)], more: more);
    } catch (e) {
      debugPrint('ChatService.page failed: $e');
      return null;
    }
  }

  /// The newest messages, oldest first.
  Future<List<ChatMessage>> loadRecent() async {
    try {
      return [for (final r in (await rows()).reversed) ChatMessage.fromRow(r)];
    } catch (e) {
      debugPrint('ChatService.loadRecent failed: $e');
      return const [];
    }
  }

  /// Fetches one message with its author, for a realtime insert that arrived
  /// without the join.
  Future<ChatMessage?> fetchOne(String id) async {
    final uid = _db.auth.currentUser?.id;
    try {
      final row =
          await _db.from(_view).select(_columns).eq('id', id).maybeSingle();
      if (row == null) return null;
      if (uid == null) return ChatMessage.fromRow(row);
      final saved = await ChatArchive.instance.save(uid, ChatArchive.room, [row]);
      ChatSaver.instance.mediaSoon(uid, saved);
      return ChatMessage.fromRow(saved.first);
    } catch (e) {
      debugPrint('ChatService.fetchOne failed: $e');
      return null;
    }
  }

  /// Subscribes to new messages and edits.
  RealtimeChannel subscribe(void Function(String messageId) onInsert) {
    final channel = _db.channel('public:chat_messages');
    channel.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: 'chat_messages',
      callback: (payload) {
        final id = payload.newRecord['id'];
        if (id != null) onInsert('$id');
      },
    ).subscribe();
    return channel;
  }

  /// Posts a text message with optional attached route. Returns null on success,
  /// or the reason it was refused.
  Future<String?> sendText(String body, {String? actionRoute, String? replyToId}) async {
    final text = body.trim();
    if (text.isEmpty) return 'Type something first.';
    final payload = <String, dynamic>{'kind': 'text', 'body': text};
    if (actionRoute != null && actionRoute.isNotEmpty) {
      payload['action_route'] = actionRoute;
    }
    if (replyToId != null && replyToId.isNotEmpty) {
      payload['reply_to_id'] = replyToId;
    }
    return _insert(payload);
  }

  /// Edits an existing text message sent by the current user.
  Future<String?> editMessage(String messageId, String newBody) async {
    final text = newBody.trim();
    if (text.isEmpty) return 'Message cannot be empty.';
    try {
      await _db.rpc('edit_chat_message', params: {
        'p_message_id': messageId,
        'p_new_body': text,
      });
      return null;
    } catch (e) {
      return readableFailure(e);
    }
  }

  /// Posts an image, with an optional caption. [bytes] should already be
  /// compressed by the caller.
  Future<String?> sendImage({
    required Uint8List bytes,
    required String extension,
    String? caption,
    String? replyToId,
  }) async {
    final path = await _upload(bytes, extension, contentTypeFor(extension));
    if (path == null) return 'That image could not be uploaded.';
    final text = caption?.trim();
    return _insert({
      'kind': 'image',
      'media_path': path,
      'body': (text == null || text.isEmpty) ? null : text,
      'reply_to_id': ?replyToId,
    });
  }

  /// Posts a voice note. [durationMs] must be 60000 or less; the server rejects
  /// more, and this exists so the user is told before the upload rather than after.
  Future<String?> sendVoice({
    required Uint8List bytes,
    required String extension,
    required int durationMs,
  }) async {
    if (durationMs <= 0) return 'That recording was empty.';
    if (durationMs > 60000) return 'Voice notes are capped at 60 seconds.';
    final path = await _upload(bytes, extension, contentTypeFor(extension));
    if (path == null) return 'That recording could not be uploaded.';
    return _insert({
      'kind': 'voice',
      'media_path': path,
      'duration_ms': durationMs,
    });
  }

  Future<String?> _insert(Map<String, dynamic> row) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return 'Sign in to post.';
    try {
      await _db.from('chat_messages').insert({...row, 'user_id': uid});
      return null;
    } catch (e) {
      return readableFailure(e);
    }
  }

  /// Uploads to the caller's own folder, which is what the storage policy allows.
  Future<String?> _upload(
      Uint8List bytes, String extension, String contentType) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return null;
    // The uid prefix is required by the bucket policy; the timestamp keeps two
    // uploads in the same second apart.
    final path =
        '$uid/${DateTime.now().millisecondsSinceEpoch}_${bytes.length}.$extension';
    try {
      await _db.storage.from(bucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );
      return path;
    } catch (e) {
      debugPrint('ChatService._upload failed: $e');
      return null;
    }
  }

  /// The copy on this phone, or a signed URL. The bucket is deliberately not
  /// public, so a link copied out of the app stops working.
  Future<String?> mediaUrl(String path) async {
    try {
      final uid = _db.auth.currentUser?.id;
      final saved = uid == null ? null : await ChatArchive.instance.mediaFile(uid, bucket, path);
      if (saved != null) return '$saved';
      return await _db.storage.from(bucket).createSignedUrl(path, 60 * 60);
    } catch (e) {
      debugPrint('ChatService.mediaUrl failed: $e');
      return null;
    }
  }

  Future<bool> report(String messageId, {String? reason}) async {
    try {
      await _db.rpc('report_chat_message',
          params: {'p_message_id': messageId, 'p_reason': reason});
      return true;
    } catch (e) {
      debugPrint('ChatService.report failed: $e');
      return false;
    }
  }

  /// Drops a message only this phone still has.
  Future<void> forget(String messageId) async {
    final uid = _db.auth.currentUser?.id;
    if (uid != null) await ChatArchive.instance.forget(uid, ChatArchive.room, messageId);
  }

  /// Admin only, enforced inside the RPC.
  Future<bool> deleteMessage(String messageId) async {
    try {
      await _db.rpc('delete_chat_message', params: {'p_message_id': messageId});
      await forget(messageId);
      return true;
    } catch (e) {
      debugPrint('ChatService.deleteMessage failed: $e');
      return false;
    }
  }

  /// Admin only. Returns the moment the mute lifts, or null if it failed.
  Future<DateTime?> muteUser(String userId, {int days = 1, String? reason}) async {
    try {
      final result = await _db.rpc('mute_chat_user',
          params: {'p_user_id': userId, 'p_days': days, 'p_reason': reason});
      return DateTime.tryParse('$result')?.toLocal();
    } catch (e) {
      debugPrint('ChatService.muteUser failed: $e');
      return null;
    }
  }

  /// When the signed-in user's own mute lifts, or null when they are not muted.
  /// Lets the composer explain itself instead of failing on send.
  Future<DateTime?> myMutedUntil() async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return null;
    try {
      final row = await _db
          .from('chat_mutes')
          .select('muted_until')
          .eq('user_id', uid)
          .maybeSingle();
      if (row == null) return null;
      final until = DateTime.tryParse('${(row as Map)['muted_until']}')?.toLocal();
      if (until == null || until.isBefore(DateTime.now())) return null;
      return until;
    } catch (e) {
      debugPrint('ChatService.myMutedUntil failed: $e');
      return null;
    }
  }

  /// Who a member can tag: people whose messages are on screen, newest first.
  /// The full member list stays with admins ([getTaggableUsers]).
  static List<ChatTaggableUser> taggableFrom(
    List<ChatMessage> newestFirst, {
    required String? myId,
    String query = '',
  }) {
    final q = query.trim().toLowerCase();
    final seen = <String>{};
    return [
      for (final m in newestFirst)
        if (m.userId != myId &&
            (m.authorName ?? '').trim().isNotEmpty &&
            m.authorName!.toLowerCase().contains(q) &&
            seen.add(m.userId))
          ChatTaggableUser(id: m.userId, name: m.authorName!.trim(), isAdmin: m.authorIsAdmin),
    ];
  }

  /// Admin-only: searches registered users to tag in the chat room.
  Future<List<ChatTaggableUser>> getTaggableUsers([String query = '']) async {
    try {
      final res = await _db.rpc('get_taggable_users', params: {
        'p_query': query.trim(),
      });
      if (res is List) {
        return res
            .map((e) =>
                ChatTaggableUser.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      return const [];
    } catch (e) {
      debugPrint('ChatService.getTaggableUsers failed: $e');
      return const [];
    }
  }

  static String contentTypeFor(String extension) {
    switch (extension.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'm4a':
      case 'mp4':
        return 'audio/mp4';
      case 'aac':
        return 'audio/aac';
      case 'mp3':
        return 'audio/mpeg';
      case 'ogg':
        return 'audio/ogg';
      default:
        return 'image/jpeg';
    }
  }

  /// Turns a thrown Postgres error into something worth showing a user.
  ///
  /// The trigger prefixes every message it raises with 'chat: ', which is the
  /// signal that the text was written for a human. Everything else — a constraint
  /// name, a permission error, a network failure — gets generic copy, so an
  /// internal detail cannot leak into the room UI.
  @visibleForTesting
  static String readableFailure(Object error) {
    final raw = error is PostgrestException ? error.message : error.toString();
    final marker = raw.indexOf('chat: ');
    if (marker != -1) {
      final message = raw.substring(marker + 'chat: '.length).trim();
      if (message.isNotEmpty) {
        // Capitalise, since it is going straight into a snackbar.
        return message[0].toUpperCase() + message.substring(1);
      }
    }
    if (error is SocketException) {
      return 'You appear to be offline.';
    }
    return 'That message could not be sent. Please try again.';
  }
}
