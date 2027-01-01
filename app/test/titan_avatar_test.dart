// Profile photos: batched lookups, caching, and falling back to the initial.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mobile/services/avatar_store.dart';
import 'package:mobile/widgets/titan_avatar.dart';

const _a = '00000000-0000-0000-0000-00000000000a';
const _b = '00000000-0000-0000-0000-00000000000b';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('ids asked for together are looked up once, and remembered', () async {
    final calls = <List<String>>[];
    final store = AvatarStore(
      loader: (ids) async {
        calls.add(ids);
        return {_a: '$_a/1.jpg'};
      },
      urlOf: (p) => 'https://x/$p',
    );
    var told = 0;
    store.addListener(() => told++);

    expect(store.urlFor(_a), isNull);
    expect(store.urlFor(_b), isNull);
    expect(store.urlFor(_a), isNull);
    expect(store.urlFor(null), isNull);
    expect(store.urlFor('not-an-id'), isNull);
    await Future<void>.delayed(Duration.zero);

    expect(calls, [
      [_a, _b],
    ]);
    expect(told, 1);
    expect(store.urlFor(_a), 'https://x/$_a/1.jpg');
    expect(store.urlFor(_b), isNull);
    await Future<void>.delayed(Duration.zero);
    expect(calls, hasLength(1));

    store.put(_a, null);
    expect(store.urlFor(_a), isNull);
    expect(told, 2);
  });

  test('a failed lookup is quiet and is not repeated on every rebuild', () async {
    var calls = 0;
    final store = AvatarStore(loader: (_) async => throw StateError('offline ${calls++}'), urlOf: (p) => p);
    for (var i = 0; i < 5; i++) {
      expect(store.urlFor(_a), isNull);
      await Future<void>.delayed(Duration.zero);
    }
    expect(calls, 1);
  });

  testWidgets('a photo added while a screen is open appears by itself', (tester) async {
    final files = <String, String>{};
    var calls = 0;
    final store = AvatarStore(
      loader: (ids) async {
        calls++;
        return {for (final id in ids) if (files[id] != null) id: files[id]!};
      },
      urlOf: (p) => 'https://x/$p',
      now: () => tester.binding.clock.now(),
    );
    await tester.pumpWidget(MaterialApp(home: TitanAvatar(userId: _a, name: 'Asha', store: store)));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);

    files[_a] = '$_a/1.jpg';
    await tester.pump(const Duration(seconds: 70));
    await tester.pump(const Duration(seconds: 70));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);

    // With no avatar left on screen, nothing keeps asking.
    await tester.pumpWidget(const SizedBox());
    final before = calls;
    await tester.pump(const Duration(minutes: 30));
    expect(calls, before);
  });

  test('a photo that no longer loads is looked up again after a minute, not at once', () async {
    var now = DateTime(2026), calls = 0;
    final store = AvatarStore(loader: (_) async => {_a: '$_a/${++calls}.jpg'}, urlOf: (p) => p, now: () => now);
    store.urlFor(_a);
    await Future<void>.delayed(Duration.zero);
    store.failed(_a, '$_a/1.jpg');
    store.urlFor(_a);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    now = now.add(const Duration(seconds: 61));
    store.urlFor(_a);
    await Future<void>.delayed(Duration.zero);
    expect(store.urlFor(_a), '$_a/2.jpg');
    expect(store.retriesFor(_a), 1);
  });

  testWidgets('shows the initial with no photo and when the photo fails to load', (tester) async {
    final store = AvatarStore(loader: (_) async => {_a: '$_a/1.jpg'}, urlOf: (p) => 'https://x/$p');
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Row(children: [
        TitanAvatar(userId: _a, name: 'Asha', store: store, onTap: () => taps++),
        TitanAvatar(userId: _b, name: ' ravi', store: store),
        TitanAvatar(userId: null, name: null, store: store),
      ]),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    expect(find.text('R'), findsOneWidget);
    expect(find.text('?'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel("Open Asha's profile"));
    expect(taps, 1);
  });
}
