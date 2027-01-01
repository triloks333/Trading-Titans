// The optional update on Home: Play decides whether there is one, the app stays
// usable while it downloads, and it only restarts while the user is on Home.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:mobile/services/app_update_service.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/widgets/home_update_card.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

AppUpdateInfo _info(UpdateAvailability a, {InstallStatus status = InstallStatus.unknown, bool flexible = true}) => AppUpdateInfo(
      updateAvailability: a,
      immediateUpdateAllowed: true,
      immediateAllowedPreconditions: null,
      flexibleUpdateAllowed: flexible,
      flexibleAllowedPreconditions: null,
      availableVersionCode: 74,
      installStatus: status,
      packageName: 'p',
      clientVersionStalenessDays: null,
      updatePriority: 0,
    );

class _Play implements PlayUpdates {
  _Play(this.info);
  AppUpdateInfo? info; // null: Play can't answer, as on a sideloaded build
  final events = StreamController<InstallStatus>.broadcast();
  var download = Completer<AppUpdateResult>();
  int installs = 0;

  @override
  Future<AppUpdateInfo> check() async => info ?? (throw Exception('no Play'));
  @override
  Future<AppUpdateResult> startDownload() => download.future;
  @override
  Stream<InstallStatus> get states => events.stream;
  @override
  Future<void> install() {
    installs++;
    return Completer<void>().future; // As the plugin: never completes.
  }
}

class _Auth extends AuthService {
  _Auth({this.armed = false, this.url = 'https://play.google.com/x'});
  final bool armed;
  final String url;
  @override
  bool get needsSoftUpdate => armed;
  @override
  String get latestVersion => armed ? '9.9.9' : '';
  @override
  String get updateUrl => url;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(url: 'http://127.0.0.1:9', anonKey: 'k');
  });

  final update = find.byKey(const Key('home_update_btn'));
  final card = find.byKey(const Key('home_update_card'));

  Future<AppUpdateService> pump(WidgetTester tester, _Play play, {_Auth? auth, bool supported = true}) async {
    final service = AppUpdateService(play: play, supported: supported);
    await tester.pumpWidget(ChangeNotifierProvider<AuthService>(
      create: (_) => auth ?? _Auth(),
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) => Column(children: [
              HomeUpdateCard(service: service),
              TextButton(
                onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('order')))),
                child: const Text('leave'),
              ),
            ]),
          ),
        ),
      ),
    ));
    await tester.pump();
    return service;
  }

  /// Ends the restart watchdog, which the test clock would flag as left running.
  Future<void> finish(WidgetTester tester) => tester.pump(const Duration(seconds: 31));

  Future<void> wait(WidgetTester tester, [int ms = 2000]) async {
    await tester.pump();
    for (var i = 0; i < ms; i += 250) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  testWidgets('no update, no card, even when app_config is ahead of the Play rollout', (tester) async {
    await pump(tester, _Play(_info(UpdateAvailability.updateNotAvailable)), auth: _Auth(armed: true));
    expect(card, findsNothing);
  });

  testWidgets('Update downloads, then the app restarts by itself on Home', (tester) async {
    final play = _Play(_info(UpdateAvailability.updateAvailable));
    await pump(tester, play);
    expect(find.text('A new version is ready'), findsOneWidget);
    await tester.tap(update);
    await tester.pump();
    play.events.add(InstallStatus.downloading);
    await wait(tester, 250);
    expect(find.text('Downloading the update'), findsOneWidget);
    expect(play.installs, 0);

    play.events.add(InstallStatus.downloaded);
    play.download.complete(AppUpdateResult.success);
    await wait(tester);
    expect(play.installs, 1);
    await finish(tester);
  });

  testWidgets('it waits to restart until the user is back on Home', (tester) async {
    final play = _Play(_info(UpdateAvailability.updateAvailable));
    await pump(tester, play);
    await tester.tap(update);
    await tester.pump();
    await tester.tap(find.text('leave'));
    await wait(tester, 1000);
    play.events.add(InstallStatus.downloaded);
    await wait(tester, 4000);
    expect(play.installs, 0, reason: 'the user is on another screen');

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await wait(tester, 3000);
    expect(play.installs, 1);
    await finish(tester);
  });

  testWidgets('saying no to Play brings the button back without an error', (tester) async {
    final play = _Play(_info(UpdateAvailability.updateAvailable));
    await pump(tester, play);
    await tester.tap(update);
    await tester.pump();
    expect(update, findsNothing);
    play.download.complete(AppUpdateResult.userDeniedUpdate);
    await wait(tester, 250);
    expect(update, findsOneWidget);
    expect(find.textContaining('stopped'), findsNothing);
  });

  testWidgets('a failed download can be retried', (tester) async {
    final play = _Play(_info(UpdateAvailability.updateAvailable));
    await pump(tester, play);
    await tester.tap(update);
    await tester.pump();
    play.events.add(InstallStatus.failed);
    await wait(tester, 250);
    expect(find.text('The update stopped. Please try again.'), findsOneWidget);
    play.download = Completer();
    await tester.tap(update);
    await tester.pump();
    play.events.add(InstallStatus.downloaded);
    await wait(tester);
    expect(play.installs, 1);
    await finish(tester);
  });

  testWidgets('a download from an earlier session asks before restarting', (tester) async {
    final play = _Play(_info(UpdateAvailability.developerTriggeredUpdateInProgress, status: InstallStatus.downloaded));
    await pump(tester, play);
    await wait(tester, 3000);
    expect(play.installs, 0);
    await tester.tap(find.text('Restart'));
    await tester.pump();
    expect(play.installs, 1);
    await finish(tester);
  });

  testWidgets('a restart that never comes is offered again', (tester) async {
    final play = _Play(_info(UpdateAvailability.developerTriggeredUpdateInProgress, status: InstallStatus.downloaded));
    await pump(tester, play);
    await tester.tap(find.text('Restart'));
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(find.text('Restart'), findsOneWidget);
  });

  testWidgets('without a Play answer, app_config decides and names the version', (tester) async {
    await pump(tester, _Play(null), auth: _Auth(armed: true));
    expect(find.text('Version 9.9.9 is ready'), findsOneWidget);
    expect(update, findsOneWidget);
  });

  testWidgets('an iPhone is never offered the Google Play link', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await pump(tester, _Play(null), auth: _Auth(armed: true), supported: false);
    final android = card.evaluate().length;
    await tester.pumpWidget(const SizedBox());
    await pump(tester, _Play(null), auth: _Auth(armed: true, url: 'https://apps.apple.com/app/id1'), supported: false);
    final apple = card.evaluate().length;
    debugDefaultTargetPlatformOverride = null;
    expect((android, apple), (0, 1));
  });
}
