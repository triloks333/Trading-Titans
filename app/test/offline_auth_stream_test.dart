// Going offline is not a crash.
//
// Supabase puts failed sign-in refreshes and failed account links on the auth
// stream as errors. In 2.0.9 the Sentry user tracker listened without an error
// handler, so each one escaped as an uncaught error (Sentry TRADING-TITANS-1,
// -3, -4 and -6).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/sentry_setup.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('errors on the auth stream do not escape the user tracker', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
    addTearDown(Supabase.instance.dispose);

    final escaped = <Object>[];
    await runZonedGuarded(() async {
      trackSignedInUser();
      final auth = Supabase.instance.client.auth;
      // ignore: invalid_use_of_internal_member
      auth.notifyException(AuthRetryableFetchException(message: "Failed host lookup: 'x.supabase.co'"));
      // ignore: invalid_use_of_internal_member
      auth.notifyException(const AuthException('Identity is already linked to another user', statusCode: 'identity_already_exists'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }, (e, _) => escaped.add(e));
    expect(escaped, isEmpty);
  });
}
