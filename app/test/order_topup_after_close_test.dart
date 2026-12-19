// Regression test for TRADING-TITANS-9 (2.0.9): a user's order failed for
// insufficient cash, they left the order screen, then tapped TOP UP on the
// snackbar that was still showing. The button read the closed screen's
// `context` and threw "Null check operator used on a null value".

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/screens/main/order_entry_screen.dart';
import 'package:mobile/services/auth_service.dart';

class _CountingAuthService extends AuthService {
  int refreshes = 0;

  @override
  Future<void> refreshUser() async => refreshes++;
}

/// Stands in for the order screen: shows the failure snackbar the same way.
class _FakeOrderScreen extends StatelessWidget {
  const _FakeOrderScreen({required this.auth});

  final AuthService auth;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(
        onPressed: () {
          final navigator = Navigator.of(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Insufficient funds'),
              duration: const Duration(minutes: 1),
              action: SnackBarAction(
                label: 'TOP UP',
                onPressed: () => openWalletTopUp(
                  navigator,
                  auth,
                  builder: (_) => const Scaffold(body: Text('Top up screen')),
                ),
              ),
            ),
          );
        },
        child: const Text('Fail order'),
      ),
    ),
  );
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'topup-test-key',
    );
  });

  testWidgets('TOP UP on the snackbar works after the order screen closed', (
    tester,
  ) async {
    final auth = _CountingAuthService();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _FakeOrderScreen(auth: auth),
                ),
              ),
              child: const Text('Open order'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open order'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fail order'));
    await tester.pumpAndSettle();

    // The user leaves the order screen; the snackbar stays up.
    Navigator.of(tester.element(find.byType(_FakeOrderScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(_FakeOrderScreen), findsNothing);
    expect(find.text('TOP UP'), findsOneWidget);

    await tester.tap(find.text('TOP UP'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Top up screen'), findsOneWidget);

    Navigator.of(tester.element(find.text('Top up screen'))).pop();
    await tester.pumpAndSettle();
    expect(auth.refreshes, 1);
  });
}
