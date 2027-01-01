// Edit profile: name, bio and phone save together; the email is changed by link.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide User;

import 'package:mobile/core/theme.dart';
import 'package:mobile/models/user.dart';
import 'package:mobile/screens/main/edit_profile_screen.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/services/avatar_store.dart';

class _Auth extends AuthService {
  @override
  User? get user => User(
        id: '00000000-0000-0000-0000-00000000a001', name: 'Asha', email: 'asha@example.com', walletBalance: 0,
        subscriptionActive: false, createdAt: DateTime(2026), totalRealizedPnl: 0, referralCode: '', isAdmin: false,
        bio: 'Learning', phone: '+919876543210',
      );
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'edit-profile-test-key');
  });
  setUp(() => AvatarStore.instance = AvatarStore(loader: (_) async => {}));

  Future<void> open(WidgetTester tester, {ProfileSaver? save, Future<void> Function(String)? changeEmail, bool canChangeEmail = true}) async {
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider<AuthService>(
      create: (_) => _Auth(),
      child: MaterialApp(
        theme: AppTheme.darkTheme,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => EditProfileScreen(save: save, changeEmail: changeEmail, canChangeEmail: canChangeEmail))),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
  }

  testWidgets('saves what changed and goes back', (tester) async {
    (String, String, String)? sent;
    await open(tester, save: ({required name, required bio, required phone}) async => sent = (name, bio, phone));
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(sent, isNull, reason: 'nothing changed yet');

    await tester.enterText(find.byKey(const Key('edit_Name')), ' Asha Patel ');
    await tester.enterText(find.byKey(const Key('edit_Phone number')), '');
    await tester.pump();
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(sent, ('Asha Patel', 'Learning', ''));
    expect(find.text('go'), findsOneWidget);
    expect(find.text('Profile updated.'), findsOneWidget);
  });

  testWidgets('a refusal is shown and nothing typed is lost', (tester) async {
    await open(tester,
        save: ({required name, required bio, required phone}) async => throw Exception('That name is reserved, please pick another.'));
    await tester.enterText(find.byKey(const Key('edit_Name')), 'Admin');
    await tester.pump();
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(find.text('That name is reserved, please pick another.'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);
  });

  testWidgets('leaving with unsaved changes asks first', (tester) async {
    await open(tester);
    await tester.enterText(find.byKey(const Key('edit_Bio')), 'New bio');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('New bio'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('go'), findsOneWidget);
  });

  testWidgets('the email is changed by a link, after a sanity check', (tester) async {
    String? sent;
    await open(tester, changeEmail: (e) async => sent = e);
    await tester.tap(find.text('Change'));
    await tester.pumpAndSettle();
    for (final (typed, problem) in [
      ('nonsense', 'Enter a valid email address.'),
      ('ASHA@example.com', 'That is already your email.'),
    ]) {
      await tester.enterText(find.byKey(const Key('new_email')), typed);
      await tester.tap(find.text('Send link'));
      await tester.pumpAndSettle();
      expect(find.text(problem), findsOneWidget);
      expect(sent, isNull);
    }
    await tester.enterText(find.byKey(const Key('new_email')), 'new@example.com');
    await tester.tap(find.text('Send link'));
    await tester.pumpAndSettle();
    expect(sent, 'new@example.com');
    expect(find.text('We sent a link to new@example.com. Open it to finish the change.'), findsOneWidget);
    expect(find.text('asha@example.com'), findsOneWidget, reason: 'nothing has changed yet');
  });

  testWidgets('a Google or Apple account cannot change its email here', (tester) async {
    await open(tester, canChangeEmail: false);
    expect(find.text('Change'), findsNothing);
    expect(find.textContaining('managed there'), findsOneWidget);
  });
}
