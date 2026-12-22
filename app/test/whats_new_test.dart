// The What's New screen: which release it shows, to whom, and that it ships
// with every version bump.

import 'dart:io';

import 'package:flutter/material.dart';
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

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('the version being built has an entry, newest first, with its picture', () {
    final pubspec = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(whatsNewReleases.first.version, pubspec.split(':')[1].trim().split('+').first,
        reason: 'add the new version to lib/core/whats_new.dart');
    expect(whatsNewReleases.first.image, isNotNull, reason: 'show the biggest change, not the crown');
    for (final r in whatsNewReleases) {
      if (r.image != null) expect(File(r.image!).existsSync(), isTrue, reason: r.image);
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
