// Reading a chat clears its alerts from the phone's tray, and only its own.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _plugin = MethodChannel('dexterous.com/flutter/local_notifications');
const _friends = 'friends_chat_channel_v1';

/// What is in the tray, as Android lists it.
var _tray = <Map<String, Object?>>[];

Map<String, Object?> _alert(int id, String title, {String? tag, String channel = _friends}) =>
    {'id': id, 'title': title, 'body': 'x', 'tag': tag, 'channelId': channel};

List<Object?> get _left => [for (final n in _tray) n['id']];

void main() {
  final service = NotificationService.instance;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_plugin, (call) async {
      final args = call.arguments;
      switch (call.method) {
        case 'initialize':
          return true;
        case 'getNotificationChannels':
          return <Object>[];
        case 'getActiveNotifications':
          return _tray.toList();
        case 'cancel':
          // Android needs the tag as well as the id.
          _tray.removeWhere((n) => n['id'] == args['id'] && n['tag'] == args['tag']);
        case 'show':
          _tray.add({
            'id': args['id'],
            'title': args['title'],
            'tag': args['platformSpecifics']['tag'],
            'channelId': args['platformSpecifics']['channelId'],
          });
      }
      return null;
    });
  });

  test('reading a group clears its alerts and no others', () async {
    _tray = [
      // Drawn by Android while the app was closed: they all have id 0.
      _alert(0, 'Asha · Admins', tag: 'friends_chat:c1:m1'),
      _alert(0, 'Ravi · Admins', tag: 'friends_chat:c1:m2'),
      _alert(0, 'Asha · Admins', tag: 'friends_chat:c2:m3'),
      _alert(0, 'Order filled', tag: 'FCM-Notification:1', channel: 'order_executed_channel_v1'),
      _alert(0, 'Asha', tag: 'titans_room:m4', channel: 'chat_channel_v2'),
    ];
    await service.clearFriendChatAlerts('c1', 'Admins');
    expect([for (final n in _tray) n['tag']], ['friends_chat:c2:m3', 'FCM-Notification:1', 'titans_room:m4']);
  });

  test('alerts sent without a chat are matched by their title', () async {
    _tray = [
      _alert(1, 'Asha · Admins', tag: 'FCM-Notification:1'),
      _alert(2, 'Ravi tagged you · Admins', tag: 'FCM-Notification:2'),
      _alert(3, 'Asha', tag: 'FCM-Notification:3'),
      _alert(4, 'Asha · Old Admins', tag: 'FCM-Notification:4'),
      _alert(5, 'Admins', tag: 'FCM-Notification:5', channel: 'news_channel_v1'),
    ];
    await service.clearFriendChatAlerts('c1', 'Admins');
    expect(_left, [3, 4, 5]);
    await service.clearFriendChatAlerts('c2', 'Asha');
    expect(_left, [4, 5]);
  });

  test('reading the Titans Room clears only Room alerts', () async {
    _tray = [
      _alert(1, 'Asha mentioned you', tag: 'titans_room:m1', channel: 'chat_channel_v2'),
      _alert(2, 'Ravi replied to you', tag: 'FCM-Notification:2', channel: 'chat_channel_v2'),
      _alert(3, 'Asha', tag: 'friends_chat:c2:m3'),
      _alert(4, 'Reward', channel: 'reward_channel_v1'),
    ];
    await service.clearRoomAlerts();
    expect(_left, [3, 4]);
  });

  test('alerts that arrive while the app is open are cleared too', () async {
    _tray = [];
    Future<void> show(int id, NotificationCategory category, Map<String, String> data) => service.showNotification(
        id: id, title: 'Someone', body: 'x', category: category, payload: jsonEncode(data));
    await show(1, NotificationCategory.friendsChat, {'tag': 'friends_chat', 'chat_id': 'c1', 'message_id': 'm1'});
    await show(2, NotificationCategory.friendsChat, {'tag': 'friends_chat', 'chat_id': 'c2', 'message_id': 'm2'});
    await show(3, NotificationCategory.chat, {'type': 'chat', 'message_id': 'm3'});
    await show(4, NotificationCategory.priceAlert, {'type': 'price_alert', 'message_id': 'm4'});
    expect([for (final n in _tray) n['tag']], ['friends_chat:c1:m1', 'friends_chat:c2:m2', 'titans_room:m3', null]);
    await service.clearFriendChatAlerts('c1', 'Someone');
    expect(_left, [2, 3, 4]);
    await service.clearRoomAlerts();
    expect(_left, [2, 4]);
  });

  test('the server names a chat the same way', () {
    final ts = File('../supabase/functions/_shared/push_channels.ts').readAsStringSync();
    expect(ts, contains(r'`titans_room:${data.message_id}`'));
    expect(ts, contains(r'`friends_chat:${data.chat_id}:${data.message_id}`'));
    final push = File('../supabase/functions/push-notification/index.ts').readAsStringSync();
    expect(push, contains('channel_id: channel, tag'));
  });
}
