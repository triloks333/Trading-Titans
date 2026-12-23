import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

typedef ChatRow = Map<String, dynamic>;

/// This phone's own copy of its chats.
///
/// The server keeps a message for 30 days. After that this copy is the only one,
/// so nothing here deletes anything unless the message was deleted for everyone,
/// its author's account is gone, or the owner of the copy asked.
///
/// Each account has its own folder, so on a shared phone nobody sees another
/// account's chats. Signing out keeps the folder for the next sign-in; deleting
/// the account deletes it. The folder is private to the app, encrypted by the
/// phone like all app data, and left out of cloud backups (see
/// `res/xml/data_extraction_rules.xml` and `AppDelegate.swift`).
class ChatArchive {
  ChatArchive._();
  static final ChatArchive instance = ChatArchive._();

  /// Titans Room. A friend chat or group uses its own id.
  static const String room = 'room';

  /// Set on a row that only this phone still has.
  static const String onlyOnPhone = 'only_on_phone';

  /// Shown in a chat where the server's part ends.
  static const String phoneOnlyNote = 'Older messages are saved only on this phone';

  static const _reply = ['reply_to_id', 'reply_user_id', 'reply_author_name', 'reply_body', 'reply_kind'];

  @visibleForTesting
  Directory? testRoot;

  final Map<String, Future<_Store>> _stores = {};

  /// Accounts deleted while the app is open. A save still running must not bring their folder back.
  final Set<String> _deleted = {};

  static String bucketFor(String chat) => chat == room ? 'chat-media' : 'friend-media';

  static int? _at(Object? raw) => DateTime.tryParse('$raw')?.microsecondsSinceEpoch;

  Future<_Store> _store(String uid) {
    if (kIsWeb || _deleted.contains(uid)) return Future.error(StateError('no chat copy here'));
    return _stores[uid] ??= _open(uid).catchError((Object e) {
      _stores.remove(uid);
      throw e;
    });
  }

  Future<Directory> _folder(String uid) async {
    final root = testRoot ?? Directory('${(await getApplicationSupportDirectory()).path}/chat_history');
    return Directory('${root.path}/${uid.replaceAll(RegExp(r'[^\w-]'), '_')}');
  }

  Future<_Store> _open(String uid) async {
    final dir = await _folder(uid);
    await Directory('${dir.path}/media').create(recursive: true);
    final db = await openDatabase('${dir.path}/chats.db', version: 1, onCreate: (db, _) async {
      await db.execute('''
        create table messages (
          chat text not null, id text not null, at integer not null, author text not null,
          row text not null, media text, media_state integer not null default 0,
          primary key (chat, id))''');
      await db.execute('create index messages_at on messages (chat, at)');
      await db.execute('create index messages_media on messages (media)');
      await db.execute('create table marks (name text primary key, value text not null)');
    });
    return _Store(db, dir);
  }

  /// Runs [work], or gives [otherwise] when this phone cannot keep a copy. A chat
  /// must still open then, so reading and drawing never depend on it.
  Future<T> _soft<T>(String uid, T otherwise, Future<T> Function(_Store s) work) async {
    try {
      return await work(await _store(uid));
    } catch (e) {
      debugPrint('ChatArchive failed: $e');
      return otherwise;
    }
  }

  /// [keep], but a failure only means the rows come back as they were.
  Future<List<ChatRow>> save(String uid, String chat, List<ChatRow> rows) async {
    try {
      return await keep(uid, chat, rows);
    } catch (e) {
      debugPrint('ChatArchive.save failed: $e');
      return rows;
    }
  }

  /// Saves rows as the server sent them. Returns them with what only the copy
  /// still knows: the quote of a message the server has since cleaned up.
  Future<List<ChatRow>> keep(String uid, String chat, List<ChatRow> rows) async {
    if (rows.isEmpty) return rows;
    final s = await _store(uid);
    final out = <ChatRow>[];
    final dropped = <String>{};
    await s.db.transaction((t) async {
      for (final fresh in rows) {
        final at = _at(fresh['created_at']);
        if (at == null) {
          out.add(fresh);
          continue;
        }
        final id = '${fresh['id']}';
        final known = (await t.query('messages',
                columns: ['row', 'media'], where: 'chat = ? and id = ?', whereArgs: [chat, id]))
            .firstOrNull;
        var row = fresh;
        if (known != null && fresh['reply_to_id'] == null && fresh['is_deleted'] != true) {
          final old = jsonDecode(known['row'] as String) as Map;
          if (old['reply_to_id'] != null) row = {...fresh, for (final k in _reply) k: old[k]};
        }
        out.add(row);
        final json = jsonEncode(row);
        final media = row['media_path'] as String?;
        if (known == null) {
          await t.insert('messages', {
            'chat': chat, 'id': id, 'at': at, 'author': '${row['user_id']}', 'row': json, 'media': media, //
          });
        } else if (known['row'] != json) {
          final sameMedia = known['media'] == media;
          if (!sameMedia && known['media'] != null) dropped.add(known['media']! as String);
          await t.update('messages', {'row': json, 'media': media, if (!sameMedia) 'media_state': 0},
              where: 'chat = ? and id = ?', whereArgs: [chat, id]);
        }
      }
    });
    await _dropFiles(s, bucketFor(chat), dropped);
    return out;
  }

  static ChatRow _read(Map<String, Object?> r) =>
      {...Map<String, dynamic>.from(jsonDecode(r['row']! as String) as Map), onlyOnPhone: true};

  /// Saved messages from before [before], newest first.
  Future<List<ChatRow>> older(String uid, String chat, {required DateTime before, required int limit}) =>
      _soft(uid, const [], (s) async => [
            for (final r in await s.db.query('messages',
                columns: ['row'],
                where: 'chat = ? and at < ?',
                whereArgs: [chat, before.microsecondsSinceEpoch],
                orderBy: 'at desc, id',
                limit: limit))
              _read(r),
          ]);

  /// The last message saved from a chat.
  Future<ChatRow?> newest(String uid, String chat) => _soft(uid, null, (s) async {
        final rows = await s.db.query('messages',
            columns: ['row'], where: 'chat = ?', whereArgs: [chat], orderBy: 'at desc, id', limit: 1);
        return rows.isEmpty ? null : _read(rows.first);
      });

  /// One message the owner deleted for themselves, after the server let go of it.
  Future<void> forget(String uid, String chat, String id) =>
      _soft(uid, null, (s) => _remove(s, 'chat = ? and id = ?', [chat, id]));

  /// Messages deleted for everyone, and everything by people whose account is gone.
  Future<void> erase(String uid, {Iterable<String> messages = const [], Iterable<String> authors = const []}) async {
    final s = await _store(uid);
    final ids = {...messages};
    for (final author in authors) {
      if (author == uid) continue;
      final theirs = await s.db.query('messages', columns: ['id'], where: 'author = ?', whereArgs: [author]);
      ids.addAll([for (final r in theirs) r['id']! as String]);
    }
    for (final id in ids) {
      await _remove(s, 'id = ?', [id]);
      // Its words are also quoted in the replies to it.
      final quotes = await s.db.query('messages', where: 'row like ?', whereArgs: ['%"reply_to_id":"$id"%']);
      for (final q in quotes) {
        final row = jsonDecode(q['row']! as String) as Map;
        await s.db.update('messages', {
          'row': jsonEncode({
            ...row,
            for (final k in _reply.skip(1))
              if (row.containsKey(k)) k: null,
          }),
        }, where: 'chat = ? and id = ?', whereArgs: [q['chat'], q['id']]);
      }
    }
  }

  Future<void> _remove(_Store s, String where, List<Object?> args) async {
    final files = await s.db.query('messages',
        columns: ['chat', 'media'], where: '$where and media is not null', whereArgs: args);
    await s.db.delete('messages', where: where, whereArgs: args);
    for (final f in files) {
      await _dropFiles(s, bucketFor(f['chat']! as String), {f['media']! as String});
    }
  }

  /// A message sent to all friends sits in several chats and shares one file.
  Future<void> _dropFiles(_Store s, String bucket, Set<String> paths) async {
    for (final path in paths) {
      final used = await s.db.query('messages', columns: ['id'], where: 'media = ?', whereArgs: [path], limit: 1);
      final file = _file(s, bucket, path);
      if (used.isEmpty && file.existsSync()) await file.delete();
    }
  }

  // ── Photos and voice messages ────────────────────────────────────────────

  /// Named by a hash: the path comes from whoever sent the message. The ending
  /// stays, because iPhones pick the audio player by it.
  File _file(_Store s, String bucket, String path) {
    final ext = RegExp(r'\.([a-zA-Z0-9]{1,5})$').firstMatch(path)?[0]?.toLowerCase() ?? '';
    return File('${s.dir.path}/media/${sha256.convert(utf8.encode('$bucket/$path'))}$ext');
  }

  /// The saved file, or null when it has not been saved.
  Future<Uri?> mediaFile(String uid, String bucket, String path) => _soft(uid, null, (s) async {
        final file = _file(s, bucket, path);
        return await file.exists() ? file.uri : null;
      });

  /// Files still to download, oldest first: those are the next to leave the server.
  Future<List<({String bucket, String path})>> missingMedia(String uid) async {
    final s = await _store(uid);
    final rows = await s.db.rawQuery("select chat = '$room' as in_room, media, min(at) as at from messages "
        'where media is not null and media_state = 0 group by 1, 2 order by 3');
    return [
      for (final r in rows)
        (bucket: r['in_room'] == 1 ? bucketFor(room) : bucketFor(''), path: r['media']! as String),
    ];
  }

  /// Stores a file. Null [bytes] means the server no longer has it, so nobody asks again.
  Future<void> putMedia(String uid, String bucket, String path, Uint8List? bytes) async {
    final s = await _store(uid);
    if (bytes != null) {
      final file = _file(s, bucket, path);
      // A download cut short must not look like a finished one.
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
    }
    await s.db.update('messages', {'media_state': bytes == null ? 2 : 1}, where: 'media = ?', whereArgs: [path]);
  }

  // ── How far the copy has got ─────────────────────────────────────────────

  Future<DateTime?> mark(String uid, String name) async {
    final s = await _store(uid);
    final rows = await s.db.query('marks', where: 'name = ?', whereArgs: [name]);
    return rows.isEmpty ? null : DateTime.tryParse(rows.first['value']! as String);
  }

  Future<void> setMark(String uid, String name, DateTime at) async {
    final s = await _store(uid);
    await s.db.insert('marks', {'name': name, 'value': at.toUtc().toIso8601String()},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Deletes an account's whole copy, when the account itself is deleted.
  Future<void> deleteAll(String uid) async {
    _deleted.add(uid);
    try {
      await (await _stores.remove(uid))?.db.close();
    } catch (_) {
      // It never opened; the folder still goes.
    }
    try {
      final dir = await _folder(uid);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('ChatArchive.deleteAll failed: $e');
    }
  }

  @visibleForTesting
  Future<void> closeForTest() async {
    for (final s in _stores.values.toList()) {
      await (await s).db.close();
    }
    _stores.clear();
    _deleted.clear();
  }
}

class _Store {
  _Store(this.db, this.dir);
  final Database db;
  final Directory dir;
}
