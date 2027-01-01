// Leaving Support tickets or Refer & Earn before the server answers must not
// touch the closed screen. Same weakness as Sentry TRADING-TITANS-C and -7.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/models/user.dart' as app_models;
import 'package:mobile/screens/main/refer_earn_screen.dart';
import 'package:mobile/screens/main/support_tickets_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide User;

/// Holds the server's answer back until the test lets it through.
var _answer = Completer<int>();
bool _holdReads = true;

class _SignedIn extends AuthService {
  @override
  app_models.User? get user => app_models.User(
    id: 'u1',
    email: 'test@example.com',
    name: 'Test User',
    walletBalance: 0,
    subscriptionActive: false,
    createdAt: DateTime(2026),
    totalRealizedPnl: 0,
    referralCode: 'TT-TEST',
    isAdmin: false,
  );
}

http.Response _reply(http.BaseRequest req, int status, Object body) =>
    http.Response(
      jsonEncode(body),
      status,
      request: req,
      headers: {'content-type': 'application/json'},
    );

Future<void> _open(WidgetTester tester, Widget screen) async {
  _answer = Completer<int>();
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthService>(
      create: (_) => _SignedIn(),
      child: MaterialApp(theme: AppTheme.darkTheme, home: screen),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

/// Closes the screen, then lets the server answer with [status].
Future<void> _leaveThenAnswer(WidgetTester tester, int status) async {
  await tester.pumpWidget(const SizedBox());
  _answer.complete(status);
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'leave-test-key',
      httpClient: MockClient((req) async {
        final path = req.url.path;
        final tickets = path.endsWith('/support_tickets');
        if (!tickets && !path.endsWith('/get_my_referrals')) {
          return _reply(req, 200, <Object>[]);
        }
        if (req.method != 'GET' || _holdReads) {
          final status = await _answer.future;
          if (status != 200) return _reply(req, status, {'message': 'refused'});
        }
        return _reply(req, 200, [
          if (tickets)
            {
              'id': 't1',
              'title': 'Chart is blank',
              'description': 'It stays blank',
              'resolved': false,
              'created_at': '2026-12-30T10:00:00Z',
            }
          else
            {'id': 'f1', 'name': 'Asha', 'created_at': '2026-12-30T10:00:00Z'},
        ]);
      }),
    );
  });

  setUp(() => _holdReads = true);

  for (final status in [200, 400]) {
    testWidgets('Support tickets: leaving while it loads ($status)', (
      tester,
    ) async {
      await _open(tester, const SupportTicketsScreen());
      await _leaveThenAnswer(tester, status);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Support tickets: leaving before a failed update answers', (
    tester,
  ) async {
    _holdReads = false;
    await _open(tester, const SupportTicketsScreen());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(
      find
          .ancestor(
            of: find.byType(AnimatedSwitcher),
            matching: find.byType(GestureDetector),
          )
          .first,
    );
    await tester.pump();
    await _leaveThenAnswer(tester, 400);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Refer & Earn: leaving while it loads', (tester) async {
    final printed = <String>[];
    final previous = debugPrint;
    debugPrint = (m, {wrapWidth}) => printed.add('$m');
    try {
      await _open(tester, const ReferEarnScreen());
      await _leaveThenAnswer(tester, 200);
    } finally {
      debugPrint = previous;
    }
    expect(tester.takeException(), isNull);
    // The screen catches its own error, so it shows only as this message.
    expect(printed.where((m) => m.contains('referral data')), isEmpty);
  });
}
