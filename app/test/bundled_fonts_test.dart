import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
// The asset lookup is only exported for tests.
// ignore: implementation_imports
import 'package:google_fonts/src/google_fonts_base.dart'
    show findFamilyWithVariantAssetPath;
// ignore: implementation_imports
import 'package:google_fonts/src/google_fonts_family_with_variant.dart';
// ignore: implementation_imports
import 'package:google_fonts/src/google_fonts_variant.dart';

/// The app's fonts must load with no network (Sentry TRADING-TITANS-A).
/// google_fonts uses a bundled file only when its name matches exactly, so
/// this checks every weight the app asks for against the files in
/// `google_fonts/`.
void main() {
  final List<String> assets = Directory('google_fonts')
      .listSync()
      .whereType<File>()
      .map((File f) => 'google_fonts/${f.uri.pathSegments.last}')
      .toList();

  String? find(String family, FontWeight weight) =>
      findFamilyWithVariantAssetPath(
        GoogleFontsFamilyWithVariant(
          family: family,
          googleFontsVariant: GoogleFontsVariant(
            fontWeight: weight,
            fontStyle: FontStyle.normal,
          ),
        ),
        assets,
        isWeb: false,
      );

  const List<FontWeight> weights = <FontWeight>[
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
  ];

  for (final String family in <String>['IBMPlexSans', 'IBMPlexMono']) {
    for (final FontWeight weight in weights) {
      test('$family ${weight.value} is bundled', () {
        expect(find(family, weight), isNotNull);
      });
    }
  }

  test('IBMPlexSerif regular is bundled', () {
    expect(find('IBMPlexSerif', FontWeight.w400), isNotNull);
  });

  test('the font licence ships with the fonts', () {
    expect(File('google_fonts/OFL.txt').existsSync(), isTrue);
  });
}
