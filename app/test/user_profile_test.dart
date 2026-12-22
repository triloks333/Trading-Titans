// The public profile: what it shows for others, for yourself, for new members
// and for admins, plus the photo editor's output.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/photo_crop_screen.dart';
import 'package:mobile/screens/main/user_profile_screen.dart';
import 'package:mobile/services/avatar_store.dart';
import 'package:mobile/services/profile_photo_service.dart';

const _id = '00000000-0000-0000-0000-00000000a001';

Map<String, dynamic> _profile([Map<String, dynamic> more = const {}]) => {
      'id': _id, 'name': 'Asha Verma', 'avatar_path': null, 'tier': 'pro', 'is_admin': false, 'is_me': false,
      'member_since': '2026-06-10T00:00:00Z', 'xp': 900, 'streak': 12,
      'trades': 1240, 'closed': 50, 'won': 31, 'won_30d': 7, 'closed_30d': 10, 'best_trade_pct': 42.5,
      'fo_trades': 640, 'options_trades': 600, 'futures_trades': 40, 'crypto_trades': 100, 'stock_trades': 500,
      'cup_badges': ['champion', 'top10', 'top10'], 'challenges_done': 9, 'followers': 14,
      'following': false, 'shares_trades': true, ...more,
    };

Future<void> _show(WidgetTester tester, Map<String, dynamic>? p, {bool admin = false}) async {
  tester.view.physicalSize = const Size(360, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.darkTheme,
    home: UserProfileScreen(userId: _id, isAdminViewer: admin, loader: (_) async => p),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'profile-test-key');
  });
  setUp(() => AvatarStore.instance = AvatarStore(loader: (_) async => {}));

  testWidgets('shows status and the trading record', (tester) async {
    await _show(tester, _profile());
    expect(find.text('Asha Verma'), findsOneWidget);
    expect(find.text('PRO'), findsOneWidget);
    expect(find.text('LEVEL 3 · TRADER'), findsOneWidget);
    expect(find.text('Member since Jun 2026 · 12-day streak'), findsOneWidget);
    expect(find.textContaining('62%'), findsOneWidget);
    expect(find.text('70% last 30 days'), findsOneWidget);
    expect(find.text('31 won'), findsOneWidget);
    expect(find.text('19 lost'), findsOneWidget);
    expect(find.text('1,240'), findsOneWidget);
    expect(find.text('640'), findsOneWidget);
    expect(find.text('+42.5%'), findsOneWidget);
    expect(find.text('Top 10 × 2'), findsOneWidget);
    expect(find.text('Follow trades (Pro)'), findsOneWidget);
    expect(find.textContaining('₹'), findsNothing);
  });

  testWidgets('others can be blocked and reported; only admins can remove a photo', (tester) async {
    await _show(tester, _profile({'avatar_path': '$_id/1.jpg'}));
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    expect(find.text('Block'), findsOneWidget);
    expect(find.text('Report profile'), findsOneWidget);
    expect(find.textContaining('(admin)'), findsNothing);
    await tester.tap(find.text('Report profile'));
    await tester.pumpAndSettle();
    expect(find.text("The photo isn't appropriate"), findsOneWidget);
  });

  testWidgets('admins get the remove options', (tester) async {
    await _show(tester, _profile({'avatar_path': '$_id/1.jpg'}), admin: true);
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    expect(find.text('Remove photo (admin)'), findsOneWidget);
  });

  testWidgets('your own profile offers a photo change and no report', (tester) async {
    await _show(tester, _profile({'is_me': true}));
    expect(find.text('This is how other members see you.'), findsOneWidget);
    expect(find.bySemanticsLabel('Change your photo'), findsOneWidget);
    expect(find.byTooltip('More options'), findsNothing);
    expect(find.text('Follow trades (Pro)'), findsNothing);
  });

  testWidgets('a new member and a very long name both fit', (tester) async {
    await _show(tester, _profile({
      'name': 'Venkatanarasimharajuvaripeta Subramaniam Krishnamurthy the Third of Trading',
      'tier': 'free', 'is_admin': true, 'trades': 0, 'closed': 0, 'won': 0, 'closed_30d': 0, 'fo_trades': 0,
      'best_trade_pct': null, 'cup_badges': [], 'streak': 0, 'shares_trades': false,
    }));
    expect(find.text('ADMIN'), findsOneWidget);
    expect(find.textContaining("hasn't closed a trade yet"), findsOneWidget);
    expect(find.text('What they trade'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a deleted account says so', (tester) async {
    await _show(tester, null);
    expect(find.text('This member is no longer on Trading Titans.'), findsOneWidget);
  });

  test('win rate needs a closed trade', () {
    expect(winRateLabel(0, 0), isNull);
    expect(winRateLabel(0, 4), '0%');
    expect(winRateLabel(2, 3), '67%');
  });

  test('photo refusals from the server are shown, other errors are not', () {
    expect(ProfilePhotoService.readableFailure(const PostgrestException(message: 'avatar: try again in an hour')), 'Try again in an hour.');
    expect(ProfilePhotoService.readableFailure(const PostgrestException(message: 'duplicate key value violates "x"')), isNot(contains('duplicate')));
  });

  testWidgets('the photo editor returns a 512 px JPEG of the middle, without hidden data', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // A wide picture: red, then green in the middle third, then blue.
    final wide = img.Image(width: 900, height: 300);
    for (final p in wide) {
      p.setRgb(p.x < 300 ? 255 : 0, p.x >= 300 && p.x < 600 ? 255 : 0, p.x >= 600 ? 255 : 0);
    }
    wide.exif.imageIfd['Make'] = 'SecretCamera';
    final source = img.encodeJpg(wide);
    expect(String.fromCharCodes(source), contains('SecretCamera'));

    Uint8List? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await Navigator.of(context)
              .push<Uint8List>(MaterialPageRoute(builder: (_) => PhotoCropScreen(bytes: source))),
          child: const Text('go'),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
    await tester.tap(find.text('Use this photo'));
    await tester.runAsync(() async {
      for (var i = 0; i < 50 && result == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      }
    });
    expect(result, isNotNull);
    expect(String.fromCharCodes(result!), isNot(contains('SecretCamera')));
    final out = img.decodeJpg(result!)!;
    expect((out.width, out.height), (512, 512));
    for (final (x, y) in [(20, 256), (256, 256), (490, 256)]) {
      final c = out.getPixel(x, y);
      expect(c.g > 200 && c.r < 60 && c.b < 60, isTrue, reason: 'at $x,$y: $c');
    }
  });
}
