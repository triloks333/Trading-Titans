// The What's New screen: which release it shows, to whom, and that it ships
// with every version bump.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mobile/core/whats_new.dart';
import 'package:mobile/widgets/whats_new_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

WhatsNewRelease _r(String v) => WhatsNewRelease(version: v, date: 'd', headline: 'Headline $v', summary: 's', improved: ['Line $v']);

void _install(String version, [Map<String, Object> prefs = const {}]) {
  SharedPreferences.setMockInitialValues(prefs);
  PackageInfo.setMockInitialValues(
      appName: 'a', packageName: 'p', version: version, buildNumber: '1', buildSignature: '');
}

class _Assets extends CachingAssetBundle {
  _Assets(this.files);
  final Map<String, Uint8List> files;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') return const StandardMessageCodec().encodeMessage(<String, Object>{})!;
    return ByteData.sublistView(files[key]!);
  }
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('the version being built has an entry, newest first, with its picture', () {
    final pubspec = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(whatsNewReleases.first.version, pubspec.split(':')[1].trim().split('+').first,
        reason: 'add the new version to lib/core/whats_new.dart');
    expect(whatsNewReleases.first.image, isNotNull, reason: 'show the biggest change, not the crown');
    if (whatsNewReleases.first.version != '2.1.5') {
      expect(whatsNewReleases.first.clip, isNotNull, reason: 'every version after 2.1.5 shows a clip of its biggest change');
    }
    for (final r in whatsNewReleases) {
      if (r.image != null) expect(File(r.image!).existsSync(), isTrue, reason: r.image);
      if (r.clip != null) {
        expect(r.image, isNotNull, reason: 'a clip needs a picture as its backup');
        expect(File(r.clip!).lengthSync(), lessThan(1024 * 1024), reason: '${r.clip} makes the app too big');
      }
    }
  });

  group('whatsNewFor', () {
    final releases = [_r('2.2.0'), _r('2.1.10'), _r('2.1.9'), _r('2.1.8')];
    WhatsNewContent? run(String installed, String? seen) => whatsNewFor(installed, seen, releases: releases);

    test('skipped versions go under "since your last update"', () {
      final c = run('2.2.0', '2.1.8')!;
      expect(c.release.version, '2.2.0');
      expect(c.earlier.map((r) => r.version), ['2.1.10', '2.1.9']);
      expect(c.sinceLastUpdate, isTrue);
    });

    test('never shows a version newer than the installed one', () {
      expect(run('2.1.10', '2.1.9')!.release.version, '2.1.10');
    });

    test('nothing for the same version, a downgrade or a release without notes', () {
      expect(run('2.2.0', '2.2.0'), isNull);
      expect(run('2.1.8', '2.2.0'), isNull);
      expect(run('2.2.1', '2.2.0'), isNull);
    });

    test('an unknown previous version does not claim "since your last update"', () {
      expect(run('2.2.0', null)!.sinceLastUpdate, isFalse);
    });
  });

  group('once per update', () {
    final current = whatsNewReleases.first.version;

    test('someone updating from an older build sees it once', () async {
      _install(current, {'theme_mode': 'dark'});
      await skipWhatsNewOnFreshInstall();
      expect((await takeWhatsNew())!.release.version, current);
      expect(await takeWhatsNew(), isNull);
    });

    test('a new install does not see it', () async {
      _install(current);
      await skipWhatsNewOnFreshInstall();
      expect(await takeWhatsNew(), isNull);
    });
  });

  group('clip', () {
    // Two frames of 200 ms each: red, then blue.
    final frames = File('test/fixtures/two_frames.webp').readAsBytesSync();
    final clip = find.byKey(const Key('whats_new_clip'));

    Future<void> open(WidgetTester tester, Uint8List bytes, {bool reduceMotion = false}) async {
      imageCache.clear();
      const release =
          WhatsNewRelease(version: '2.2.0', date: 'd', headline: 'H', summary: 's', image: 'still', clip: 'clip');
      await tester.pumpWidget(MaterialApp(
        home: DefaultAssetBundle(
          bundle: _Assets({'still': frames, 'clip': bytes}),
          child: MediaQuery(
            data: MediaQueryData(disableAnimations: reduceMotion),
            child: const Scaffold(body: WhatsNewDialog(WhatsNewContent(release, [], sinceLastUpdate: true))),
          ),
        ),
      ));
    }

    // Decoding is real work, outside the test's fake clock.
    Future<void> play(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 250));
    }

    double opacity(WidgetTester tester) =>
        tester.widget<AnimatedOpacity>(find.descendant(of: clip, matching: find.byType(AnimatedOpacity))).opacity;
    Object? shown(WidgetTester tester) =>
        tester.widget<RawImage>(find.descendant(of: clip, matching: find.byType(RawImage))).image;

    testWidgets('stays hidden until it is ready, then plays, and stops with the screen', (tester) async {
      await open(tester, frames);
      expect(opacity(tester), 0);
      for (var i = 0; i < 10 && opacity(tester) == 0; i++) {
        await play(tester);
      }
      expect(opacity(tester), 1);
      final seen = <int>{};
      for (var i = 0; i < 10; i++) {
        seen.add(identityHashCode(shown(tester)));
        await play(tester);
      }
      expect(seen.length, greaterThan(2), reason: 'it repeats');
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 3; i++) {
        await play(tester);
      }
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'it keeps playing after the screen is gone');
    });

    testWidgets('keeps the picture when animations are off', (tester) async {
      await open(tester, frames, reduceMotion: true);
      await play(tester);
      expect(clip, findsNothing);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('keeps the picture when the clip cannot be opened', (tester) async {
      await open(tester, Uint8List.fromList([1, 2, 3]));
      for (var i = 0; i < 5; i++) {
        await play(tester);
      }
      expect(find.descendant(of: clip, matching: find.byType(RawImage)), findsNothing);
      expect(find.byType(RawImage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('lists sections, opens earlier updates and closes, on a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final content = WhatsNewContent(
      const WhatsNewRelease(version: '2.2.0', date: 'd', headline: 'H', summary: 's', improved: ['Better'], fixed: ['Mended']),
      [_r('2.1.9')],
      sinceLastUpdate: true,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showWhatsNew(c, content), child: const Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final t in ['What\'s new', 'v2.2.0', 'Improved', 'Better', 'Fixed', 'Mended']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.text('Line 2.1.9'), findsNothing);
    await tester.ensureVisible(find.text('Also since your last update'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Also since your last update'));
    await tester.pumpAndSettle();
    expect(find.text('Line 2.1.9'), findsOneWidget);
    await tester.tap(find.byKey(const Key('whats_new_close')));
    await tester.pumpAndSettle();
    expect(find.byType(WhatsNewDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
