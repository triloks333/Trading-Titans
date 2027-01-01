// Plans & top-ups: segments, selectable cards, footer and the free-mode gate.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/currency.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/subscribe_screen.dart';
import 'package:mobile/services/app_flags_service.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/currency_service.dart';
import 'package:mobile/services/plan_service.dart';
import 'package:mobile/services/theme_service.dart';
import 'package:mobile/widgets/pro_pass_offer_dialog.dart';
import 'package:mobile/widgets/upgrade_sheet.dart';

Future<void> _loadFonts() async {
  final sans = File('C:/Windows/Fonts/arial.ttf'), mono = File('C:/Windows/Fonts/consola.ttf');
  if (!sans.existsSync() || !mono.existsSync()) return;
  final variants = ['regular', 'italic', for (final w in [100, 200, 300, 500, 600, 700, 800, 900]) ...['$w', '${w}italic']];
  for (final (family, file) in [('IBMPlexSans', sans), ('IBMPlexMono', mono)]) {
    for (final v in variants) {
      await (FontLoader('${family}_$v')..addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())))).load();
    }
  }
}

PlanOption _p(String sku, String tier, String kind, String title, int paise, {int? was, double grant = 0, double stipend = 0, int? usd, String interval = 'monthly'}) => PlanOption(
      sku: sku, tier: tier, kind: kind, title: title, pricePaise: paise, priceUsdCents: usd,
      billingInterval: kind == 'subscription' ? interval : null, cashGrant: grant, monthlyStipend: stipend, compareAtPaise: was,
    );

final _catalogue = [
  _p('pro_m', 'pro', 'subscription', 'Pro', 7450, was: 14900, stipend: 5000),
  _p('titan_m', 'titan', 'subscription', 'Titan', 39950, was: 79900, stipend: 20000),
  _p('topup_plus', 'free', 'topup', 'Plus Pack', 29950, was: 59900, grant: 100000),
  _p('topup_mini', 'free', 'topup', 'Mini Pack', 2900, grant: 5000),
];

class _Abroad extends CurrencyService {
  _Abroad() : super.forTesting();
  @override
  TradingLocation? get location => TradingLocation.outsideIndia;
}

Future<void> _pump(WidgetTester tester, {CurrencyService? currency, List<PlanOption>? catalogue}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => AuthService()),
      ChangeNotifierProvider.value(value: ThemeService()),
      ChangeNotifierProvider.value(value: AppFlagsService.instance),
      ChangeNotifierProvider<CurrencyService>.value(value: currency ?? CurrencyService.instance),
      ChangeNotifierProvider.value(value: PlanService.instance),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: SubscribeScreen(catalogue: catalogue ?? _catalogue)),
  ));
  await tester.pumpAndSettle();
}

ElevatedButton _pay(WidgetTester tester) => tester.widget<ElevatedButton>(find.ancestor(of: find.text('Pay with UPI'), matching: find.byWidgetPredicate((w) => w is ElevatedButton)));

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await _loadFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'plans-test-key');
  });

  tearDown(() {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', false);
    PlanService.instance.debugSet();
  });

  testWidgets('free mode shows the educational screen', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', false);
    await _pump(tester);
    expect(find.text('Educational Mode'), findsOneWidget);
  });

  testWidgets('subscriptions: starter is current, Pro preselected, struck price, pay enabled', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    await _pump(tester);
    expect(find.text('Starter'), findsOneWidget);
    expect(find.text('CURRENT'), findsOneWidget);
    expect(find.text('POPULAR'), findsOneWidget);
    expect(find.text('FLAGSHIP'), findsOneWidget);
    expect(find.text('50% OFF'), findsWidgets);
    expect(find.text('Pro · for 30 days'), findsOneWidget, reason: 'cheapest paid plan is the default pick');
    expect(_pay(tester).onPressed, isNotNull);
    final llp = find.textContaining('Kashivwealth Management LLP');
    await tester.scrollUntilVisible(llp, 150, scrollable: find.byType(Scrollable).first);
    expect(llp, findsOneWidget);
    await tester.scrollUntilVisible(find.text('Titan'), -150, scrollable: find.byType(Scrollable).first);

    await tester.tap(find.text('Titan'));
    await tester.pump();
    expect(find.text('Titan · for 30 days'), findsOneWidget);
  });

  testWidgets('top-ups list one-time packs and switch the footer', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    await _pump(tester);
    await tester.tap(find.bySemanticsLabel('Top-ups'));
    await tester.pumpAndSettle();
    expect(find.text('Starter'), findsNothing);
    expect(find.text('TOP-UP'), findsOneWidget);
    expect(find.text('Mini Pack · one-time'), findsOneWidget, reason: 'cheapest pack first');
    await tester.tap(find.text('Plus Pack'));
    await tester.pump();
    expect(find.text('Plus Pack · one-time'), findsOneWidget);
    expect(find.textContaining('GPay · PhonePe'), findsOneWidget);
  });

  testWidgets('dollar accounts see only plans sold in dollars, paid by card', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    await _pump(tester, currency: _Abroad(), catalogue: [
      _p('pro_week', 'pro', 'subscription', 'Pro 7-day pass', 2900, interval: 'weekly'),
      _p('pro_monthly', 'pro', 'subscription', 'Pro Monthly', 14900, usd: 200),
    ]);
    expect(find.text('Pro 7-day pass'), findsNothing, reason: 'the server refuses it in dollars');
    expect(find.text('Pro Monthly · for 30 days'), findsOneWidget);
    expect(find.text('Pay by card'), findsOneWidget);
    expect(find.text('Pay with UPI'), findsNothing);
    expect(find.textContaining('GPay'), findsNothing);
  });

  // The catalogue from 1 January 2027: everything under ₹100.
  final newPrices = [
    _p('pro_trial_week', 'pro', 'subscription', 'Pro 7-day trial', 100, interval: 'weekly'),
    _p('pro_week', 'pro', 'subscription', 'Pro 7-day pass', 2900, interval: 'weekly'),
    _p('pro_monthly', 'pro', 'subscription', 'Pro Monthly', 5900, stipend: 50000, usd: 69),
    _p('titan_monthly', 'titan', 'subscription', 'Titan Monthly', 9900, stipend: 500000, usd: 99),
    _p('topup_max', 'topup', 'one_time', 'Max', 9900, grant: 1000000, usd: 99),
  ];

  Future<void> expectNoMentorship(WidgetTester tester) async {
    await tester.scrollUntilVisible(find.text('Frequently Asked Questions'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Frequently Asked Questions'));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp('mentor', caseSensitive: false), skipOffstage: false), findsNothing);
    expect(find.text('Does my plan renew by itself?', skipOffstage: false), findsOneWidget);
  }

  testWidgets('new prices: no mentorship, no ₹29 week, no yearly toggle', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    await _pump(tester, catalogue: newPrices);
    expect(find.text('Pro Monthly · for 30 days'), findsOneWidget);
    expect(find.text('₹59'), findsWidgets);
    expect(find.text('Pro 7-day pass'), findsNothing);
    expect(find.text('Annual'), findsNothing);
    expect(find.text('Titan Monthly', skipOffstage: false), findsOneWidget);
    await expectNoMentorship(tester);
  });

  testWidgets('a running Pro plan can be extended; Titan is offered first', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    PlanService.instance.debugSet(tier: 'pro', planEndsAt: DateTime(2027, 1, 30, 12));
    await _pump(tester, catalogue: newPrices);
    expect(find.text('Your Pro plan runs until 30 Jan. It does not renew by itself.'), findsOneWidget);
    expect(find.text('Titan Monthly · for 30 days'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Pro Monthly'), 150, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Pro Monthly'));
    await tester.pump();
    expect(find.text('Pro Monthly · 30 more days after 30 Jan'), findsOneWidget);
    expect(_pay(tester).onPressed, isNotNull);
  });

  testWidgets('a running Pro plan is not sold again when the server cannot extend it', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    PlanService.instance.debugSet(tier: 'pro');
    await _pump(tester, catalogue: newPrices);
    await tester.scrollUntilVisible(find.text('Pro Monthly'), 150, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Pro Monthly'));
    await tester.pump();
    expect(find.text('Titan Monthly · for 30 days'), findsOneWidget, reason: 'the pick did not move');
  });

  testWidgets('Titan includes Pro, so only Titan can be extended', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    PlanService.instance.debugSet(tier: 'titan', planEndsAt: DateTime(2027, 1, 30, 12));
    await _pump(tester, catalogue: newPrices);
    expect(find.text('Titan Monthly · 30 more days after 30 Jan'), findsOneWidget);
    expect(find.text('IN TITAN', skipOffstage: false), findsOneWidget);
  });

  testWidgets('someone on a 7-day pass is offered Pro, and sees when the pass ends', (tester) async {
    AppFlagsService.instance.debugSetFlag('monetization_enabled', true);
    PlanService.instance.debugSet(tier: 'pro', passEndsAt: DateTime(2027, 1, 3, 12));
    await _pump(tester, catalogue: newPrices);
    expect(find.text('Your 7-day Pro pass runs until 3 Jan. It does not renew by itself.'), findsOneWidget);
    expect(find.text('Pro Monthly · for 30 days'), findsOneWidget);
  });

  testWidgets('the pop-up quotes the catalogue price, or none', (tester) async {
    await tester.pumpWidget(MaterialApp(home: ProMonthDialog(price: '₹59', onStart: () {})));
    expect(find.text('Get Pro for 30 days at ₹59'), findsOneWidget);
    expect(find.text('Start Pro for ₹59'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(home: ProMonthDialog(onStart: () {})));
    expect(find.text('Get Pro for 30 days'), findsOneWidget);
    expect(find.textContaining('₹'), findsNothing);
  });

  test('the upgrade pitch is the ₹1 week while it applies, then Pro Monthly', () {
    PlanService.instance.debugSet(trialEligible: true, prices: {'pro_monthly': 5900});
    expect(pitchSku(), 'pro_trial_week');
    PlanService.instance.debugSet(prices: {'pro_monthly': 5900});
    expect(pitchSku(), 'pro_monthly');
    expect(pitchSku(needsTitan: true), 'titan_monthly');
    expect(PlanService.instance.rupeePrice('pro_monthly'), '₹59');
    expect(PlanService.instance.rupeePrice('titan_monthly'), isNull);
  });
}
