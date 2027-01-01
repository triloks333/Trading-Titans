import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The app used to download its fonts from fonts.gstatic.com while running, so
/// every dropped connection became an error (Sentry TRADING-TITANS-A) and the
/// text fell back to the phone's own font. All fonts now ship in assets/fonts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const weights = [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
    FontWeight.w800, // google_fonts picks Bold, the heaviest IBM Plex.
  ];

  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('every font the app uses loads with no network', () async {
    for (final w in weights) {
      // pendingFonts throws if any of these is missing from the app.
      await GoogleFonts.pendingFonts([
        GoogleFonts.ibmPlexSans(fontWeight: w),
        GoogleFonts.ibmPlexMono(fontWeight: w),
        GoogleFonts.ibmPlexSerif(fontWeight: w),
      ]);
    }
    await GoogleFonts.pendingFonts([
      GoogleFonts.ibmPlexSans(fontStyle: FontStyle.italic),
      GoogleFonts.ibmPlexSansTextTheme(),
    ]);
  });

  test('main() turns font downloads off', () {
    expect(
      File('lib/main.dart').readAsStringSync(),
      contains('GoogleFonts.config.allowRuntimeFetching = false;'),
    );
  });

  // Fails when a screen starts using a font that is not in assets/fonts.
  test('no screen asks for a font that is not bundled', () {
    final problems = <String>[];
    final call = RegExp(r'GoogleFonts\.(\w+)\(');
    final weight = RegExp(r'FontWeight\.(\w+)');
    const families = {
      'ibmPlexSans',
      'ibmPlexMono',
      'ibmPlexSerif',
      'ibmPlexSansTextTheme',
    };
    const lightWeights = {'w100', 'w200', 'w300'};

    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final m in weight.allMatches(source)) {
        if (lightWeights.contains(m[1])) problems.add('${file.path}: ${m[0]}');
      }
      for (final m in call.allMatches(source)) {
        if (!families.contains(m[1])) problems.add('${file.path}: ${m[0]}');
        final args = _arguments(source, m.end);
        if (args.contains('FontStyle.italic') &&
            (m[1] != 'ibmPlexSans' || args.contains('FontWeight.'))) {
          problems.add('${file.path}: italic ${m[0]}');
        }
      }
    }
    expect(
      problems,
      isEmpty,
      reason: 'Add the .ttf to assets/fonts and to this test.',
    );
  });
}

/// The text between the bracket that ends at [start] and its closing bracket.
String _arguments(String source, int start) {
  var depth = 1;
  var i = start;
  while (i < source.length && depth > 0) {
    if (source[i] == '(') depth++;
    if (source[i] == ')') depth--;
    i++;
  }
  return source.substring(start, i);
}
