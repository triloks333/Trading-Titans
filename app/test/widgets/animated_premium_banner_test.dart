import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/services/plan_service.dart';
import 'package:mobile/widgets/animated_premium_banner.dart';

void main() {
  testWidgets('AnimatedPremiumBanner renders title, badge, CTA and responds to tap', (tester) async {
    var tapped = false;
    PlanService.instance.debugSet(prices: {'topup_mini': 2900, 'topup_max': 9900, 'pro_trial_week': 100});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AnimatedPremiumBanner(
            onTap: () {
              tapped = true;
            },
          ),
        ),
      ),
    );

    // Initial frame
    expect(find.text('START FROM ₹29'), findsOneWidget);
    expect(find.text('Boost Your Capital'), findsOneWidget);
    expect(find.text('Top Up Now'), findsOneWidget);

    // Pump frames to ensure animations progress smoothly without error
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 1500));

    // Tap the banner
    await tester.tap(find.byType(AnimatedPremiumBanner));
    await tester.pump();

    expect(tapped, isTrue);
  });
}
