import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/unknown_route_sink.dart';

Widget _app({RouteFactory? onUnknownRoute}) => MaterialApp(
  home: const Scaffold(body: Text('home')),
  onUnknownRoute: onUnknownRoute,
);

void main() {
  testWidgets('without onUnknownRoute a pushed deep link crashes (the bug)', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.binding.handlePushRoute('/login-callback?code=abc');
    await tester.pump();
    expect(tester.takeException(), isNotNull);
  });

  testWidgets('a deep link pushed by the platform is swallowed', (
    tester,
  ) async {
    await tester.pumpWidget(_app(onUnknownRoute: (s) => UnknownRouteSink(s)));
    await tester.binding.handlePushRoute('/login-callback?code=abc');
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('home'), findsOneWidget);
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    expect(nav.canPop(), isFalse);
  });

  testWidgets('a sink under another route removes itself, not the top route', (
    tester,
  ) async {
    await tester.pumpWidget(_app(onUnknownRoute: (s) => UnknownRouteSink(s)));
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.pushNamed('/unknown');
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('detail')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('detail'), findsOneWidget);
    expect(tester.takeException(), isNull);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    expect(nav.canPop(), isFalse);
  });

  testWidgets('a cold start on a deep link opens on home', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: const Scaffold(body: Text('home')),
        initialRoute: '/login-callback?code=abc',
        onUnknownRoute: (s) => UnknownRouteSink(s),
      ),
    );
    await tester.pump();
    await tester.pump();
    // Debug builds report the ignored initial route; release builds stay quiet.
    // Either way the app opens on home instead of crashing.
    final e = tester.takeException();
    expect(
      e == null || '$e'.contains('Could not navigate to initial route'),
      isTrue,
    );
    expect(find.text('home'), findsOneWidget);
  });
}
