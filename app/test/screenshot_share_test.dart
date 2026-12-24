// The popup after a screenshot, against a stubbed backend.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/churn_telemetry_service.dart';
import 'package:mobile/services/friend_chat_service.dart';
import 'package:mobile/widgets/screenshot_send_sheet.dart';
import 'package:mobile/widgets/screenshot_share.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Map<String, dynamic> _chat(String id, String name, {bool group = false}) => {
      'id': id,
      'kind': group ? 'group' : 'direct',
      'name': name,
      'other_user_id': group ? null : 'user-$name',
      'member_count': group ? 3 : 2,
    };

void main() {
  /// Every request that would send something.
  final sends = <(String, Map<String, dynamic>)>[];
  String? refusal;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('com.llfbandit.app_links/events'), (_) async => null);
    // Titans Room needs a signed-in user before it sends.
    String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final user = {
      'id': 'user-Me',
      'aud': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, dynamic>{},
      'user_metadata': <String, dynamic>{},
    };
    final jwt = '${part({'alg': 'HS256'})}.${part({'sub': 'user-Me', 'exp': 4102444800})}.x';
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'screenshot-test-key',
      httpClient: MockClient((req) async {
        final path = req.url.path;
        http.Response json(Object? body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code,
            request: req, headers: {'content-type': 'application/json; charset=utf-8'});
        if (path.contains('/storage/')) {
          sends.add(('upload', {'path': path}));
          return json({'Key': 'k', 'Id': 'i'});
        }
        final fn = req.url.pathSegments.last;
        if (fn == 'user') return json(user);
        if (fn == 'send_chat_message' || fn == 'chat_messages') {
          sends.add((fn, Map<String, dynamic>.from(jsonDecode(req.body) as Map)));
          if (fn == 'send_chat_message' && refusal != null) return json({'message': refusal, 'code': 'P0001'}, 400);
          return json('m1');
        }
        if (fn == 'my_friend_chats') return json([_chat('c-gang', 'Nifty Gang', group: true), _chat('c-asha', 'Asha')]);
        return json([]);
      }),
    );
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': jwt,
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': 'r',
      'user': user,
    }));
  });

  setUp(() async {
    sends.clear();
    refusal = null;
    FriendChatService.openChatId = null;
    await (await SharedPreferences.getInstance()).setBool('chat_rules_agreed_v1', true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> show(WidgetTester tester, {bool enabled = true, double textScale = 1}) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      navigatorKey: AuthService.navigatorKey,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: ScreenshotShare(enabled: enabled, child: child!),
      ),
      home: const Scaffold(body: Center(child: Text('My portfolio'))),
    ));
  }

  /// What the phone does when someone takes a screenshot.
  Future<void> screenshot(WidgetTester tester) async {
    ChurnTelemetryService.instance.recordScreenshot();
    // Drawing the screen to a picture needs real time, which tests otherwise fake.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Finder popup() => find.text('Share this screenshot?');

  Future<void> openChats(WidgetTester tester) async {
    await show(tester);
    await screenshot(tester);
    await tester.tap(find.text('Titans chat'));
    await settle(tester);
  }

  testWidgets('a screenshot shows one popup, which leaves by itself and sends nothing', (tester) async {
    await show(tester);
    expect(popup(), findsNothing);
    await screenshot(tester);
    expect(popup(), findsOneWidget);
    await screenshot(tester);
    expect(popup(), findsOneWidget);
    await tester.pump(ScreenshotShare.autoHide);
    await settle(tester);
    expect(popup(), findsNothing);
    expect(sends, isEmpty);
  });

  testWidgets('it can be closed, and fits large text on a small phone', (tester) async {
    await show(tester, textScale: 2);
    await screenshot(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await settle(tester);
    expect(popup(), findsNothing);
  });

  testWidgets('nothing appears outside the signed-in app', (tester) async {
    await show(tester, enabled: false);
    await screenshot(tester);
    expect(popup(), findsNothing);
  });

  testWidgets('inside a private chat it asks people to check first', (tester) async {
    await show(tester);
    FriendChatService.openChatId = 'c-asha';
    await screenshot(tester);
    expect(find.textContaining('private chat'), findsOneWidget);
  });

  testWidgets('it goes only to the chosen chats, after Send', (tester) async {
    await openChats(tester);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('Titans Room'), lessThan(top('Nifty Gang')));
    expect(top('Nifty Gang'), lessThan(top('Asha')));
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);

    await tester.tap(find.text('Titans Room'));
    await tester.tap(find.text('Asha'));
    await tester.enterText(find.byType(TextField), 'up 4% today');
    await tester.pump();
    expect(sends, isEmpty);

    await tester.tap(find.text('Send to 2 chats'));
    await settle(tester);
    final room = sends.singleWhere((s) => s.$1 == 'chat_messages').$2;
    expect((room['kind'], room['body']), ('image', 'up 4% today'));
    final friend = sends.singleWhere((s) => s.$1 == 'send_chat_message').$2;
    expect((friend['p_chat'], friend['p_kind'], friend['p_body']), ('c-asha', 'image', 'up 4% today'));
    expect(find.text('Send screenshot'), findsNothing);
    expect(find.text('Sent to Titans Room and Asha'), findsOneWidget);
  });

  testWidgets('a chat that refuses it says why and stays chosen', (tester) async {
    refusal = 'friends: that message has a word that is not allowed';
    await openChats(tester);
    await tester.tap(find.text('Titans Room'));
    await tester.tap(find.text('Asha'));
    await tester.pump();
    await tester.tap(find.text('Send to 2 chats'));
    await settle(tester);
    expect(find.textContaining('word that is not allowed'), findsOneWidget);
    expect(find.text('Send to Asha'), findsOneWidget);
  });

  testWidgets('the chat rules come first, and closing them sends nothing', (tester) async {
    await (await SharedPreferences.getInstance()).remove('chat_rules_agreed_v1');
    await openChats(tester);
    await tester.tap(find.text('Asha'));
    await tester.pump();
    await tester.tap(find.text('Send to Asha'));
    await settle(tester);
    expect(find.text('Chat rules'), findsOneWidget);
    await tester.tapAt(const Offset(180, 5));
    await settle(tester);
    expect(sends, isEmpty);
    expect(find.text('Send screenshot'), findsOneWidget);
  });

  test('who it was sent to reads as a sentence', () {
    expect(sentToLabel(['Asha']), 'Asha');
    expect(sentToLabel(['Asha', 'Ravi']), 'Asha and Ravi');
    expect(sentToLabel(['Asha', 'Ravi', 'Meera']), 'Asha and 2 more');
  });
}
