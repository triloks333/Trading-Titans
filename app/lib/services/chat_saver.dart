import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_archive.dart';
import 'chat_service.dart';
import 'friend_chat_service.dart';

/// Brings [ChatArchive] up to date each time the app opens, whether or not anyone
/// opens a chat: the server deletes messages after 30 days, so a chat that was
/// only saved when read would lose what nobody scrolled to.
class ChatSaver {
  ChatSaver._();
  static final ChatSaver instance = ChatSaver._();

  /// Messages can be edited for a while, so the newest ones are read again.
  static const _settle = Duration(minutes: 20);
  static const _rest = Duration(minutes: 10);

  final _archive = ChatArchive.instance;
  Future<void>? _running;
  Future<void>? _fetching;
  (String, DateTime)? _finished;
  bool _reported = false;

  SupabaseClient get _db => Supabase.instance.client;

  /// Never throws. Runs once at a time, and at most every ten minutes.
  Future<void> run() => _running ??= _run().whenComplete(() => _running = null);

  Future<void> _run() async {
    final user = _db.auth.currentUser;
    if (kIsWeb || user == null || user.isAnonymous) return;
    final last = _finished;
    if (last != null && last.$1 == user.id && DateTime.now().difference(last.$2) < _rest) return;
    try {
      await sync(user.id);
      _finished = (user.id, DateTime.now());
    } catch (e, st) {
      // The next time the app opens tries again, from where this got to.
      debugPrint('ChatSaver failed: $e');
      // Being offline is normal. A phone that cannot write its copy will lose chats.
      if (e is! PostgrestException && !_reported && '$e'.contains('DatabaseException')) {
        _reported = true;
        unawaited(Sentry.captureException(e, stackTrace: st));
      }
    }
  }

  @visibleForTesting
  Future<void> sync(String uid) async {
    await _eraseGone(uid);
    await _catchUp(uid, ChatArchive.room, ChatService.pageSize, (before) => ChatService.instance.rows(before: before));
    for (final chat in await FriendChatService.instance.chatRows()) {
      final id = '${chat['id']}';
      final last = DateTime.tryParse('${chat['last_at']}');
      final upto = await _archive.mark(uid, 'upto:$id');
      if (chat['last_id'] == null || last == null || upto != null && !last.isAfter(upto)) continue;
      await _catchUp(
          uid, id, FriendChatService.pageSize, (before) => FriendChatService.instance.rows(id, before: before));
    }
    await saveMedia(uid);
    // Tells the server this person has a full copy, so the clean-up can wait for enough of them.
    if (_db.auth.currentUser?.id == uid) await _ask('chat_copy_saved');
  }

  /// Null when the server does not have the function yet; the copy is saved without it.
  Future<Object?> _ask(String fn, [Map<String, dynamic>? params]) async {
    try {
      return await _db.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202') return null;
      rethrow;
    }
  }

  /// Reads a chat from the newest message back to where the last run finished.
  /// The mark only moves once there is no gap left.
  Future<void> _catchUp(
      String uid, String chat, int pageSize, Future<List<ChatRow>> Function(DateTime? before) page) async {
    final upto = await _archive.mark(uid, 'upto:$chat');
    DateTime? before, newest;
    while (true) {
      final rows = await page(before);
      if (_db.auth.currentUser?.id != uid) throw StateError('signed out while saving');
      if (rows.isEmpty) break;
      await _archive.keep(uid, chat, rows);
      final oldest = DateTime.parse('${rows.last['created_at']}');
      newest ??= DateTime.parse('${rows.first['created_at']}');
      if (rows.length < pageSize || upto != null && !oldest.isAfter(upto)) break;
      before = oldest;
    }
    if (newest == null) return;
    final settled = DateTime.now().toUtc().subtract(_settle);
    final next = newest.isBefore(settled) ? newest : settled;
    if (upto == null || next.isAfter(upto)) await _archive.setMark(uid, 'upto:$chat', next);
  }

  /// Takes out what was deleted for everyone, and people who deleted their account.
  Future<void> _eraseGone(String uid) async {
    final since = await _archive.mark(uid, 'erased');
    final gone = await _ask('chat_erased', {'p_since': since?.toUtc().toIso8601String()});
    if (gone is! Map) return;
    List<String> ids(String key) => [for (final id in (gone[key] as List? ?? const [])) '$id'];
    await _archive.erase(uid, messages: ids('messages'), authors: ids('users'));
    await _archive.setMark(uid, 'erased', DateTime.parse('${gone['now']}'));
  }

  /// Downloads photos and voice messages that are not on this phone yet.
  Future<void> saveMedia(String uid) =>
      _fetching ??= _saveMedia(uid).whenComplete(() => _fetching = null);

  Future<void> _saveMedia(String uid) async {
    Object? failed;
    for (final f in await _archive.missingMedia(uid)) {
      if (_db.auth.currentUser?.id != uid) return;
      try {
        await _archive.putMedia(uid, f.bucket, f.path, await _db.storage.from(f.bucket).download(f.path));
      } on StorageException catch (e) {
        // Gone, or from someone this person blocked. Anything else is worth another try.
        if (e.statusCode == '404' || e.message.toLowerCase().contains('not found')) {
          await _archive.putMedia(uid, f.bucket, f.path, null);
        } else {
          failed = e;
        }
      }
    }
    if (failed != null) throw failed;
  }

  /// After a chat on screen received a photo or voice message.
  void mediaSoon(String uid, List<ChatRow> rows) {
    if (kIsWeb || !rows.any((r) => r['media_path'] != null)) return;
    unawaited(saveMedia(uid).catchError((Object e) => debugPrint('ChatSaver.mediaSoon failed: $e')));
  }
}
