// Replying and tagging in the Titans Room: the quote on a reply, the bar above
// the composer, and who a member is offered after typing @.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/chat_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/chat_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Map<String, dynamic> _row(
  String id,
  String author,
  String body, [
  Map<String, dynamic> extra = const {},
]) => {
  'id': id,
  'user_id': 'user-$author',
  'kind': 'text',
  'body': body,
  'created_at': '2026-12-20T10:00:00Z',
  'author_name': author,
  'author_tier': 'free',
  ...extra,
};

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'chat-reply-test-key',
      httpClient: MockClient((req) async {
        final rows = req.url.path.endsWith('/chat_feed')
            ? [
                _row('m3', 'Ravi', 'me too', {'reply_to_id': 'gone'}),
                _row('m2', 'Ravi', 'why?', {
                  'reply_to_id': 'm1',
                  'reply_author_name': 'Asha Rao',
                  'reply_body': 'bought nifty',
                  'reply_kind': 'text',
                }),
                _row('m1', 'Asha Rao', 'hello room'),
              ]
            : [];
        return http.Response(
          jsonEncode(rows),
          200,
          request: req,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  });

  Future<void> pumpRoom(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final previous = FlutterError.onError;
    addTearDown(() => FlutterError.onError = previous);
    FlutterError.onError = (d) {
      if (!'${d.exception}'.contains('google_fonts')) previous?.call(d);
    };
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AuthService(),
        child: MaterialApp(theme: AppTheme.darkTheme, home: const ChatScreen()),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('a reply quotes the original, and says when it was removed', (
    tester,
  ) async {
    await pumpRoom(tester);
    expect(find.text('bought nifty'), findsOneWidget);
    expect(find.text('Message removed'), findsOneWidget);
    FlutterError.onError = FlutterError.presentError;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Reply shows who is being answered and can be cancelled', (
    tester,
  ) async {
    await pumpRoom(tester);
    await tester.longPress(find.text('hello room', findRichText: true));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.tap(find.text('Reply'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Replying to Asha Rao'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel reply'));
    await tester.pump();
    expect(find.text('Replying to Asha Rao'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'a member typing @ is offered people from the room, never @everyone',
    (tester) async {
      await pumpRoom(tester);
      await tester.enterText(find.byType(TextField).first, '@as');
      await tester.pump();
      expect(find.text('@Asha Rao'), findsOneWidget);
      expect(find.text('@everyone'), findsNothing);
      await tester.tap(find.text('@Asha Rao'));
      await tester.pump();
      expect(find.text('@Asha Rao '), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );

  test('the columns the room asks for include the reply', () {
    expect(
      ChatMessage.fromRow(
        _row('m2', 'Ravi', 'why?', {'reply_to_id': 'm1'}),
      ).replyToId,
      'm1',
    );
  });
}
