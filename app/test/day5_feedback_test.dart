// Day 5 of the 100-ideas plan: offline screens, report a problem, plain order
// confirmations and the Play rating ask after a profitable sale.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:mobile/models/order.dart';
import 'package:mobile/widgets/error_state.dart';
import 'package:mobile/widgets/order_feedback.dart';
import 'package:mobile/widgets/report_issue_sheet.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

Order _order({String side = 'buy', double qty = 10, double total = 29483, double pnl = 0, String status = 'executed'}) => Order(
      id: 'o1',
      symbol: 'NSE:RELIANCE',
      name: 'Reliance Industries',
      market: 'stock',
      side: side,
      quantity: qty,
      price: total / qty,
      total: total,
      realizedPnl: pnl,
      status: status,
    );

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('offline screens', () {
    test('spots errors that mean no internet', () {
      expect(isOfflineError(Exception('SocketException: Failed host lookup: example.supabase.co')), isTrue);
      expect(isOfflineError('ClientException with SocketException: Connection refused'), isTrue);
      expect(isOfflineError(Exception('TimeoutException after 0:00:10')), isTrue);
      expect(isOfflineError(Exception('PostgrestException: permission denied')), isFalse);
      expect(isOfflineError(null), isFalse);
    });

    testWidgets('says "You\'re offline" and hides the report link', (tester) async {
      await tester.pumpWidget(_wrap(ErrorState(error: Exception('SocketException: Failed host lookup'), onRetry: () {})));
      expect(find.text("You're offline"), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byKey(const Key('error_report_problem')), findsNothing);
    });

    testWidgets('other errors keep their message and offer a report', (tester) async {
      await tester.pumpWidget(_wrap(const ErrorState(message: 'Network is down.', error: 'boom')));
      expect(find.text("Couldn't load"), findsOneWidget);
      expect(find.text('Network is down.'), findsOneWidget);
      expect(find.byKey(const Key('error_report_problem')), findsOneWidget);
    });
  });

  group('report a problem', () {
    test('says which version and screen it came from', () {
      expect(reportContextLine(version: '2.1.2', build: '72', screen: 'titans_cup'), 'App 2.1.2 (72) · screen: titans_cup');
      expect(reportContextLine(version: '2.1.2', build: '72'), 'App 2.1.2 (72)');
    });
  });

  group('order confirmation', () {
    test('quantities read naturally', () {
      expect(orderQtyText(10), '10');
      expect(orderQtyText(0.25), '0.25');
      expect(orderQtyText(1.5), '1.5');
    });

    test('says what was bought or sold, and the result of a sale', () {
      final buy = orderConfirmationText(_order(), isBuy: true, symbol: 'NSE:RELIANCE');
      expect(buy, startsWith('Bought 10 RELIANCE for '));
      expect(buy, endsWith('.'));

      final win = orderConfirmationText(_order(side: 'sell', total: 29600, pnl: 117), isBuy: false, symbol: 'NSE:RELIANCE');
      expect(win, startsWith('Sold 10 RELIANCE for '));
      expect(win, contains('· profit '));

      final loss = orderConfirmationText(_order(side: 'sell', total: 29400, pnl: -83), isBuy: false, symbol: 'NSE:RELIANCE');
      expect(loss, contains('· loss '));

      final pending = orderConfirmationText(_order(status: 'pending'), isBuy: true, symbol: 'NSE:RELIANCE');
      expect(pending, 'Buy order for 10 RELIANCE is placed. It fills when the market and your price allow.');
    });
  });

  group('rating ask', () {
    final now = DateTime(2026, 12, 21, 12);

    test('only after a profitable sale', () {
      expect(shouldAskForRating(done: false, now: now, realizedPnl: 120), isTrue);
      expect(shouldAskForRating(done: false, now: now, realizedPnl: 0), isFalse);
      expect(shouldAskForRating(done: false, now: now, realizedPnl: -40), isFalse);
    });

    test('never after they rated, and at most every 60 days', () {
      expect(shouldAskForRating(done: true, now: now, realizedPnl: 120), isFalse);
      expect(shouldAskForRating(done: false, lastAsked: now.subtract(const Duration(days: 10)), now: now, realizedPnl: 120), isFalse);
      expect(shouldAskForRating(done: false, lastAsked: now.subtract(const Duration(days: 61)), now: now, realizedPnl: 120), isTrue);
    });
  });
}
