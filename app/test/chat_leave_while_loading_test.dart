// Leaving the chat before its messages arrive must not crash the app
// (Sentry TRADING-TITANS-C: _isGuest read the closed screen's context).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/chat_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Holds the room's messages back until the test lets them through.
var _feed = Completer<void>();

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'chat-leave-test-key',
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('/chat_feed')) await _feed.future;
        return http.Response(
          jsonEncode(<Object>[]),
          200,
          request: req,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  });

  testWidgets('leaving the chat while it loads does not crash', (tester) async {
    _feed = Completer<void>();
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
    await tester.pump(const Duration(milliseconds: 50));

    // The person backs out before the messages come in.
    await tester.pumpWidget(const SizedBox());
    _feed.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(tester.takeException(), isNull);
  });
}
