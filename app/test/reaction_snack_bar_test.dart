import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/widgets/reaction_snack_bar.dart';

class _ShowingScreen extends StatelessWidget {
  const _ShowingScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () {
            showReactionSnackBar(
              context,
              text: 'Nice trade',
              actionLabel: 'Open',
              destination: (_) => const Scaffold(body: Text('Destination')),
            );
            // The screen that showed the snackbar goes away while it is still visible.
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('Other screen')),
              ),
            );
          },
          child: const Text('Show'),
        ),
      ),
    );
  }
}

void main() {
  testWidgets(
    'snackbar button still works after the screen that showed it is gone',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _ShowingScreen()));

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(find.text('Other screen'), findsOneWidget);
      expect(find.text('Nice trade'), findsOneWidget);

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Destination'), findsOneWidget);
    },
  );

  testWidgets('no button when there is no destination', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () =>
                  showReactionSnackBar(context, text: 'Just a note'),
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    expect(find.text('Just a note'), findsOneWidget);
    expect(find.byType(SnackBarAction), findsNothing);
  });
}
