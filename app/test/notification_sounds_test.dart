// Settings > Notification sounds: the library, how a choice reaches the phone and
// the server, and the screens.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mobile/core/notification_sound_library.dart';
import 'package:mobile/core/theme.dart';
import 'package:mobile/screens/main/notification_sounds_screen.dart';
import 'package:mobile/services/notification_service.dart';
import 'package:mobile/services/notification_sounds.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The phone's notification settings, as the plugin sees them.
final _channels = <String, Map<dynamic, dynamic>>{};
final _shown = <Map<dynamic, dynamic>>[];
final _calls = <MethodCall>[];
Object? _picked;
bool _cutFails = false;

const _plugin = MethodChannel('dexterous.com/flutter/local_notifications');
const _sounds = MethodChannel('tt/notification_sounds');

String? _soundOf(String id) => _channels[id]?['sound'] as String?;
String _chatId() => _channels.keys.singleWhere((k) => k.startsWith('chat'));

Future<void> _pump(WidgetTester tester, Widget home) async {
  // A fresh instance, made on this test's own clock.
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: home));
  await tester.pumpAndSettle();
}

void main() {
  final service = NotificationService.instance;
  Map<String, SoundPick>? saved;
  var online = true;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    SharedPreferences.setMockInitialValues({});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_plugin, (call) async {
      final args = call.arguments;
      switch (call.method) {
        case 'initialize':
        case 'areNotificationsEnabled':
          return true;
        case 'getNotificationChannels':
          return _channels.values.toList();
        case 'createNotificationChannel':
          // Android ignores a second create with the same id.
          _channels.putIfAbsent(args['id'] as String, () => {...args as Map, 'ledColor': 0, 'bypassDnd': false});
        case 'deleteNotificationChannel':
          _channels.remove(args);
        case 'show':
          _shown.add(args as Map);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_sounds, (call) async {
      _calls.add(call);
      if (call.method == 'pick') return _picked;
      if (call.method == 'clipExists') return true;
      if (call.method == 'saveClip') {
        if (_cutFails) throw PlatformException(code: 'failed');
        return 'content://com.kwm.tradingtitans.sounds/clip.wav';
      }
      return null;
    });
    service.readToken = () async => 'token';
    service.saveToken = (_, picks) async {
      if (online) saved = picks;
      return online;
    };
  });

  setUp(() {
    online = true;
    _cutFails = false;
    _calls.clear();
    _shown.clear();
  });

  test('the library, the script and the sound files agree', () {
    final files = [for (final (_, sounds) in kNotificationSoundLibrary) for (final s in sounds) s.file];
    expect(files.toSet().length, files.length);
    final titles = [for (final (_, sounds) in kNotificationSoundLibrary) for (final s in sounds) s.title];
    expect(titles.toSet().length, titles.length);

    final onDisk = Directory('android/app/src/main/res/raw')
        .listSync()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.ogg'))
        .map((n) => n.replaceAll('.ogg', ''))
        .toSet();
    expect(files.toSet(), onDisk);
    expect(File('android/app/src/main/res/raw/keep.xml').readAsStringSync(), contains('@raw/lib_*'));

    final script = File('../scripts/sounds/make_notification_sounds.py').readAsStringSync();
    expect({for (final m in RegExp(r'^    "(\w+)": \(mix', multiLine: true).allMatches(script)) m[1]}, onDisk);
  });

  test('a new sound gets its own channel, the server hears first, and the old one goes', () async {
    await service.alertSounds();
    expect(_soundOf('chat_channel_v2'), 'chat');
    // The person had turned vibration off for chat in phone settings.
    _channels['chat_channel_v2']!['enableVibration'] = false;

    var oldThereWhenSaved = false;
    final save = service.saveToken;
    service.saveToken = (t, picks) {
      oldThereWhenSaved = _channels.containsKey('chat_channel_v2') && _channels.containsKey(picks['chat']!.channelId);
      return save(t, picks);
    };
    addTearDown(() => service.saveToken = save);

    expect(await service.setSound(NotificationCategory.chat, const SoundChoice(SoundSource.library, 'Coin', 'lib_money_coin')), isTrue);
    expect(oldThereWhenSaved, isTrue);
    final id = _chatId();
    expect(id, startsWith('chat_sound_'));
    expect(_soundOf(id), 'lib_money_coin');
    expect(_channels[id]!['enableVibration'], isFalse);
    expect(saved!.keys, ['chat']);
    expect(saved!['chat']!.channelId, id);
    // Nothing else moved.
    expect(_soundOf('news_channel_v1'), 'news');

    // An alert that arrives while the app is open uses it too.
    await service.showNotification(id: 1, title: 't', body: 'b', category: NotificationCategory.chat);
    expect(_shown.single['platformSpecifics']['channelId'], id);
    expect(_shown.single['platformSpecifics']['sound'], 'lib_money_coin');

    final prefs = await SharedPreferences.getInstance();
    final kept = jsonDecode(prefs.getString('notification_sound_picks')!) as Map;
    expect(kept['chat']['channel'], id);
    expect((await NotificationSounds.instance.load())['chat']!.choice.title, 'Coin');
  });

  test('without a connection the old sound stays', () async {
    final before = _channels.keys.toSet();
    online = false;
    expect(await service.setSound(NotificationCategory.chat, SoundChoice.silent), isFalse);
    expect(_channels.keys.toSet(), before);
    final chat = (await service.alertSounds()).firstWhere((a) => a.category == NotificationCategory.chat);
    expect(chat.choice.title, 'Coin');
  });

  test('silent, phone default and original', () async {
    await service.setSound(NotificationCategory.news, SoundChoice.silent);
    expect(_channels.values.singleWhere((c) => c['name'] == 'News')['playSound'], isFalse);
    await service.setSound(NotificationCategory.news, SoundChoice.phoneDefault);
    final byDefault = _channels.values.singleWhere((c) => c['name'] == 'News');
    expect(byDefault['playSound'], isTrue);
    expect(byDefault['sound'], isNull);
    await service.setSound(NotificationCategory.news, NotificationService.originalSoundFor(NotificationCategory.news));
    expect(_channels.values.singleWhere((c) => c['name'] == 'News')['sound'], 'news');
  });

  test('what phone settings say wins and is shown', () async {
    Future<PhoneOverride?> league() async =>
        (await service.alertSounds()).firstWhere((a) => a.category == NotificationCategory.league).override;
    final channel = _channels['league_channel_v1']!;
    final before = {...channel};
    expect(await league(), isNull);
    channel['sound'] = 'content://settings/system/other';
    channel['soundSource'] = 1;
    expect(await league(), PhoneOverride.changed);
    channel['importance'] = Importance.low.value;
    expect(await league(), PhoneOverride.silenced);
    channel['importance'] = Importance.none.value;
    expect(await league(), PhoneOverride.off);
    channel.addAll(before);
  });

  testWidgets('tap to hear, then use', (tester) async {
    await _pump(tester, const NotificationSoundsScreen());
    for (final c in ['Order Executed', 'Titans Room', 'News']) {
      expect(find.text(c), findsOneWidget);
    }
    await tester.tap(find.text('Rewards'));
    await tester.pumpAndSettle();
    expect(tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed, isNull);
    await tester.ensureVisible(find.text('Gong'));
    await tester.tap(find.text('Gong'));
    await tester.pump();
    expect(_calls.last.method, 'play');
    expect(_calls.last.arguments, {'raw': 'lib_bold_gong'});
    await tester.tap(find.text('Use this sound'));
    await tester.pumpAndSettle();
    expect(find.text('Gong'), findsOneWidget);
    expect(find.text('Rewards sound changed'), findsOneWidget);
    expect(saved!['reward']!.choice.value, 'lib_bold_gong');
  });

  testWidgets('a song is cut to at most 10 seconds from where the person chooses', (tester) async {
    _picked = {'uri': 'content://music/1', 'title': 'My Song', 'durationMs': 200000};
    await _pump(tester, const NotificationSoundsScreen());
    await tester.tap(find.text('Price Alerts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose a song or audio file'));
    await tester.pumpAndSettle();
    expect(find.text('0:00 to 0:10'), findsOneWidget);
    await tester.tap(find.byTooltip('Start 1 second later'));
    await tester.pump();
    expect(find.text('0:01 to 0:11'), findsOneWidget);
    // To the very end: never past it.
    await tester.drag(find.byType(Slider).first, const Offset(600, 0));
    await tester.pump();
    expect(find.text('3:10 to 3:20'), findsOneWidget);
    expect(_calls.last.arguments, {'uri': 'content://music/1', 'startMs': 190000, 'lengthMs': 10000});

    _cutFails = true;
    await tester.tap(find.text('Use this part'));
    await tester.pumpAndSettle();
    expect(find.textContaining("Couldn't use that part"), findsOneWidget);

    _cutFails = false;
    await tester.tap(find.text('Use this part'));
    await tester.pumpAndSettle();
    expect(find.text('My Song'), findsOneWidget);
    final pick = saved!['price_alert']!;
    expect(pick.choice.source, SoundSource.phone);
    expect(_soundOf(pick.channelId), 'content://com.kwm.tradingtitans.sounds/clip.wav');
  });

  testWidgets('a short file is used whole', (tester) async {
    await _pump(
        tester,
        const SoundTrimScreen(
            category: NotificationCategory.chat, audio: (uri: 'u', title: 'Beep', length: Duration(milliseconds: 700))));
    expect(find.byType(Slider), findsNothing);
    await tester.tap(find.byTooltip('Play this part'));
    await tester.pump();
    expect(_calls.last.arguments, {'uri': 'u', 'startMs': 0, 'lengthMs': 700});
  });
}
