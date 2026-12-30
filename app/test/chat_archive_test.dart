// This phone's copy of its chats: what it saves, what it shows once the server
// has let go of messages older than 30 days, and what it must erase.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/chat_screen.dart';
import 'package:mobile/screens/main/friend_chat_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/chat_archive.dart';
import 'package:mobile/services/chat_saver.dart';
import 'package:mobile/services/chat_service.dart';
import 'package:mobile/services/friend_chat_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = 'user-Me', _friend = 'c-asha';
final _start = DateTime.utc(2026, 11, 1, 10);

/// Message [n]; a bigger number is newer.
Map<String, dynamic> _row(int n, {String author = 'Asha', String? body, Map<String, dynamic> extra = const {}}) => {
      'id': 'm$n',
      'user_id': 'user-$author',
      'kind': 'text',
      'body': body ?? 'message $n',
      'media_path': null,
      'created_at': _start.add(Duration(minutes: n)).toIso8601String(),
      'is_deleted': false,
      'author_name': author,
      'author_tier': 'free',
      'reply_to_id': null,
      ...extra,
    };

Map<String, dynamic> _photo(int n, String path) => _row(n, body: 'photo $n', extra: {'kind': 'image', 'media_path': path});

void main() {
  final archive = ChatArchive.instance;
  final room = <Map<String, dynamic>>[], friends = <Map<String, dynamic>>[];
  final files = <String, List<int>>{};
  final calls = <String>[];
  var erased = <String, List<String>>{};
  var serverIsOld = false, failOlderPages = false;
  late Directory dir;

  Future<void> signIn(String id) async {
    String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 36000;
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': '${part({'alg': 'HS256'})}.${part({'sub': id, 'exp': exp})}.${part('x')}',
      'token_type': 'bearer',
      'expires_in': 36000,
      'expires_at': exp,
      'refresh_token': 'r',
      'user': {'id': id, 'aud': 'authenticated', 'created_at': '2026-01-01T00:00:00Z', 'app_metadata': {}, 'user_metadata': {}},
    }));
  }

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'chat-archive-test-key',
      httpClient: MockClient((req) async {
        final fn = req.url.pathSegments.last;
        calls.add(fn);
        http.Response json(Object? body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code,
            request: req, headers: {'content-type': 'application/json; charset=utf-8'});
        http.Response page(List<Map<String, dynamic>> all, String? before) {
          if (before != null && failOlderPages) return json({'message': 'offline'}, 500);
          final rows = [
            for (final r in all)
              if (before == null || DateTime.parse('${r['created_at']}').isBefore(DateTime.parse(before))) r,
          ]..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
          return json(rows.take(50).toList());
        }

        if (req.url.path.contains('/storage/v1/object/')) {
          if (req.url.path.contains('/sign/')) return json({'signedURL': '/object/sign/x'});
          final bytes = files[fn];
          return bytes == null
              ? json({'statusCode': '404', 'error': 'not_found', 'message': 'Object not found'}, 404)
              : http.Response.bytes(bytes, 200, request: req);
        }
        if (fn == 'chat_feed') return page(room, req.url.queryParameters['created_at']?.substring(3));
        final args = req.body.startsWith('{') ? jsonDecode(req.body) as Map : const {};
        if (serverIsOld && fn.startsWith('chat_')) return json({'code': 'PGRST202', 'message': 'no function'}, 404);
        return switch (fn) {
          'friend_chat_feed' => page(friends, args['p_before'] as String?),
          'my_friend_chats' => json([
              {
                'id': _friend, 'kind': 'direct', 'name': 'Asha', 'other_user_id': 'user-Asha', 'member_count': 2, //
                'last_id': friends.lastOrNull?['id'], 'last_at': friends.lastOrNull?['created_at'],
                'last_kind': 'text', 'last_body': friends.lastOrNull?['body'],
              },
            ]),
          'chat_erased' => json({'now': '2026-12-23T10:00:00Z', ...erased}),
          _ => json(null),
        };
      }),
    );
  });

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('chat_archive');
    archive.testRoot = dir;
    room.clear();
    friends.clear();
    files.clear();
    calls.clear();
    erased = {};
    serverIsOld = failOlderPages = false;
    await signIn(_me);
  });

  tearDown(() async {
    await archive.closeForTest();
    dir.deleteSync(recursive: true);
  });

  Future<List<ChatMessage>> wholeRoom() async {
    final out = <ChatMessage>[];
    while (true) {
      final page = (await ChatService.instance.page(before: out.lastOrNull?.createdAt))!;
      out.addAll(page.messages);
      if (!page.more) return out;
    }
  }

  List<File> savedFiles(String uid) => Directory('${dir.path}/$uid/media').listSync().whereType<File>().toList();

  test('everything is saved, and still opens after the server has let go of it', () async {
    room.addAll([for (var n = 1; n <= 120; n++) n == 5 ? _photo(5, 'a/5.jpg') : _row(n)]);
    friends.addAll([for (var n = 1; n <= 60; n++) _row(n)]);
    files['5.jpg'] = [1, 2, 3];
    await ChatSaver.instance.sync(_me);
    expect(calls.last, 'chat_copy_saved');

    room.removeRange(0, 90);
    friends.clear();
    files.clear();
    final all = await wholeRoom();
    expect([for (final m in all) m.id], [for (var n = 120; n >= 1; n--) 'm$n'], reason: 'in order, no gap, nothing twice');
    expect(all.where((m) => m.onlyOnPhone).length, 90);
    expect(all.firstWhere((m) => m.id == 'm91').onlyOnPhone, isFalse);

    final url = await ChatService.instance.mediaUrl('a/5.jpg');
    expect(File.fromUri(Uri.parse(url!)).readAsBytesSync(), [1, 2, 3]);

    final chat = await FriendChatService.instance.page(_friend);
    expect(chat.messages, hasLength(50));
    expect(chat.more, isTrue);
    final rest = await FriendChatService.instance.page(_friend, before: chat.messages.last.createdAt);
    expect(rest.messages.last.id, 'm1');
    expect(rest.more, isFalse);
    expect((await FriendChatService.instance.chats(previews: true)).single.last?.body, 'message 60', reason: 'a quiet chat keeps its last line');
  });

  test('a save cut short starts again without leaving a hole', () async {
    room.addAll([for (var n = 1; n <= 120; n++) _row(n)]);
    failOlderPages = true;
    await expectLater(ChatSaver.instance.sync(_me), throwsA(anything));
    expect(await archive.mark(_me, 'upto:room'), isNull);
    failOlderPages = false;
    await ChatSaver.instance.sync(_me);
    room.clear();
    expect(await wholeRoom(), hasLength(120));
  });

  test('an app newer than the server still saves', () async {
    serverIsOld = true;
    room.add(_row(1));
    await ChatSaver.instance.sync(_me);
    room.clear();
    expect(await wholeRoom(), hasLength(1));
  });

  test('on a shared phone nobody sees another account\'s chats', () async {
    room.add(_photo(1, 'a/1.jpg'));
    files['1.jpg'] = [1];
    await ChatSaver.instance.sync(_me);
    room.clear();
    await signIn('user-Other');
    expect(await wholeRoom(), isEmpty);
    expect(await archive.mediaFile('user-Other', 'chat-media', 'a/1.jpg'), isNull);
    await signIn(_me);
    expect(await wholeRoom(), hasLength(1), reason: 'signing back in brings it back');

    await archive.deleteAll(_me);
    expect(Directory('${dir.path}/$_me').existsSync(), isFalse);
    expect(await wholeRoom(), isEmpty);
    expect(Directory('${dir.path}/$_me').existsSync(), isFalse, reason: 'a late save must not bring it back');
  });

  test('deleted for everyone, or account deleted, goes from the copy too', () async {
    room.addAll([
      _photo(1, 'a/1.jpg'),
      _row(2, author: 'Ravi', body: 'bye'),
      _row(3, extra: {'reply_to_id': 'm1', 'reply_author_name': 'Asha', 'reply_body': 'photo 1', 'reply_kind': 'image'}),
      _row(4, author: 'Me'),
    ]);
    files['1.jpg'] = [1];
    await ChatSaver.instance.sync(_me);
    expect(savedFiles(_me), hasLength(1));
    room.clear();
    erased = {
      'messages': ['m1'],
      'users': ['user-Ravi', _me],
    };
    await ChatSaver.instance.sync(_me);
    final left = await wholeRoom();
    expect([for (final m in left) m.id], ['m4', 'm3'], reason: 'my own stay until I delete my account');
    expect(left.last.replyBody, isNull, reason: 'the quote goes as well');
    expect(savedFiles(_me), isEmpty);
  });

  test('an edit replaces the saved words, and a quote survives its message', () async {
    room.add(_row(2, extra: {'reply_to_id': 'm1', 'reply_author_name': 'Ravi', 'reply_body': 'first', 'reply_kind': 'text'}));
    await wholeRoom();
    room[0] = _row(2, body: 'edited');
    final now = await wholeRoom();
    expect(now.single.body, 'edited');
    expect(now.single.replyBody, 'first');
    room.clear();
    expect((await wholeRoom()).single.body, 'edited');
    await ChatService.instance.forget('m2');
    expect(await wholeRoom(), isEmpty);
  });

  test('a file the server lost is asked for once', () async {
    room.add(_photo(1, 'a/1.jpg'));
    await ChatSaver.instance.sync(_me);
    expect(calls, contains('1.jpg'));
    calls.clear();
    await ChatSaver.instance.sync(_me);
    expect(calls, isNot(contains('1.jpg')));
  });

  Future<void> show(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final previous = FlutterError.onError;
    addTearDown(() => FlutterError.onError = previous);
    FlutterError.onError = (d) {
      if (!'${d.exception}'.contains('google_fonts')) previous?.call(d);
    };
    await tester.pumpWidget(ChangeNotifierProvider(
      create: (_) => AuthService(),
      child: MaterialApp(theme: AppTheme.darkTheme, home: home),
    ));
    for (var i = 0; i < 15; i++) {
      // Saved chats come from real files.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final (name, screen) in [
    ('Titans Room', const ChatScreen() as Widget),
    ('a friend chat', const FriendChatScreen(chat: FriendChat(id: _friend, name: 'Asha', otherUserId: 'user-Asha'))),
  ]) {
    testWidgets('$name says which messages only this phone has, and offers only what still works', (tester) async {
      final all = name == 'Titans Room' ? room : friends;
      await tester.runAsync(() async {
        all.addAll([_row(1, body: 'long ago'), _row(2, body: 'just now')]);
        await ChatSaver.instance.sync(_me);
        all.removeAt(0);
      });
      await show(tester, screen);
      final note = tester.getCenter(find.text(ChatArchive.phoneOnlyNote)).dy;
      expect(tester.getCenter(find.textContaining('long ago')).dy, lessThan(note));
      expect(tester.getCenter(find.textContaining('just now')).dy, greaterThan(note));

      await tester.longPress(find.textContaining('long ago'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Delete for me'), findsOneWidget);
      expect(find.textContaining('Report'), findsNothing);
      expect(find.text('Reply'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    });
  }
}
