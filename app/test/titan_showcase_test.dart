// The home tour's steps exist only while the tour can run (Sentry TRADING-TITANS-F).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:showcaseview/showcaseview.dart';

import 'package:mobile/widgets/titan_showcase.dart';

Widget _wrap(bool enabled) => MaterialApp(
      // ignore: deprecated_member_use, the app itself still builds ShowCaseWidget
      home: ShowCaseWidget(
        builder: (_) => Scaffold(
          body: TitanShowcase(
            enabled: enabled,
            showcaseKey: GlobalKey(),
            title: 'Tools',
            description: 'Search markets.',
            child: const Text('Tools'),
          ),
        ),
      ),
    );

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  testWidgets('off: shows only the child, with no tour step', (tester) async {
    await tester.pumpWidget(_wrap(false));
    expect(find.text('Tools'), findsOneWidget);
    expect(find.byType(Showcase), findsNothing);
  });

  testWidgets('on: wraps the child in a tour step', (tester) async {
    await tester.pumpWidget(_wrap(true));
    await tester.pump();
    expect(find.text('Tools'), findsOneWidget);
    expect(find.byType(Showcase), findsOneWidget);
  });
}
