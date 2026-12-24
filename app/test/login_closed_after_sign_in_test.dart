// A sign-in that finishes after the Sign in screen has closed must not crash
// (Sentry TRADING-TITANS-D: setState in _submit's finally on a closed screen).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/auth/login_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/theme_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Signs in only when the test says so.
class _SlowAuth extends AuthService {
  final done = Completer<void>();

  @override
  Future<void> login(String email, String password) => done.future;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'login-closed-test-key');
  });

  testWidgets('sign-in finishing after the screen closed does not crash', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final previous = FlutterError.onError;
    addTearDown(() => FlutterError.onError = previous);
    FlutterError.onError = (d) {
      if (!'${d.exception}'.contains('google_fonts')) previous?.call(d);
    };

    final auth = _SlowAuth();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthService>.value(value: auth),
        ChangeNotifierProvider.value(value: ThemeService()),
      ],
      child: MaterialApp(theme: AppTheme.darkTheme, home: const LoginScreen()),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Sign in').last);
    await tester.pump();

    // Signing in swaps the Sign in screen for the app before login returns.
    await tester.pumpWidget(const SizedBox());
    auth.done.complete();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
  });
}
