// Regression tests for two Sentry crashes in 2.0.9 where a screen called
// setState after it had already closed:
// - TRADING-TITANS-8: Create account, register() finished after the sign-in
//   listener had replaced the screen.
// - TRADING-TITANS-7: Option chain, the user left before the chain loaded.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/auth/register_screen.dart';
import 'package:mobile/screens/main/option_chain_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/theme_service.dart';

/// An HttpClient whose requests fail only after two seconds, so a screen is
/// still waiting on the network when the test closes it.
class _SlowHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future<HttpClientRequest>.delayed(
        const Duration(seconds: 2),
        () => throw const SocketException('offline'),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// register() waits until the test decides how it ends.
class _SlowAuthService extends AuthService {
  final pending = Completer<void>();

  @override
  Future<void> register(
    String email,
    String password,
    String name, {
    String? referralCode,
  }) => pending.future;
}

Future<void> _startSignUp(WidgetTester tester, _SlowAuthService auth) async {
  tester.view.physicalSize = const Size(390, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthService>.value(value: auth),
        ChangeNotifierProvider.value(value: ThemeService()),
      ],
      child: MaterialApp(
        theme: AppTheme.darkTheme,
        home: const RegisterScreen(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
  await tester.enterText(find.byType(TextField).at(0), 'Test User');
  await tester.enterText(find.byType(TextField).at(1), 'test@example.com');
  await tester.enterText(find.byType(TextField).at(2), 'Abcdef1!');
  await tester.tap(find.byType(Checkbox));
  await tester.pump();
  await tester.tap(find.widgetWithText(ElevatedButton, 'Create account'));
  await tester.pump();
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'unmount-test-key',
    );
  });

  testWidgets(
    'Create account: a sign-up that fails after the screen closed does not crash',
    (tester) async {
      final auth = _SlowAuthService();
      await _startSignUp(tester, auth);

      // The sign-in listener swaps the whole screen out mid sign-up.
      await tester.pumpWidget(const MaterialApp(home: Text('Home')));
      auth.pending.completeError(Exception('network'));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Home'), findsOneWidget);
    },
  );

  testWidgets(
    'Create account: a sign-up that succeeds after the screen closed does not crash',
    (tester) async {
      final auth = _SlowAuthService();
      await _startSignUp(tester, auth);

      await tester.pumpWidget(const MaterialApp(home: Text('Home')));
      auth.pending.complete();
      await tester.pump();

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Option chain: leaving before the chain loads does not crash', (
    tester,
  ) async {
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: const OptionChainScreen(
            underlyingSymbol: 'NIFTY',
            spotPrice: 24318.45,
          ),
        ),
      );
      // Leave while the chain request is still waiting on the network.
      await tester.pumpWidget(const MaterialApp(home: Text('Back')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }, createHttpClient: (_) => _SlowHttpClient());

    expect(tester.takeException(), isNull);
    expect(find.text('Back'), findsOneWidget);
  });
}
