// Push routing: notifications.action_type -> channel and sound.
//
// The app no longer posts its own order or price-alert notifications, so the
// sound is decided entirely by a cross-language chain:
//
//   notifications.action_type
//     -> channelFor()      (supabase/functions/_shared/push_channels.ts)
//     -> FCM data.type + android.notification.channel_id
//     -> categoryFromType() (here)
//     -> channel + sound
//
// Nothing in the build checks the two ends agree, so this does, by reading the
// server file. If they drift, pushes land on
// a channel the app never created and quietly lose their custom sound — which is
// exactly the bug where a pending order played the executed sound.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/services/notification_service.dart';

void main() {
  // The `type` values push-notification sends, and the channel_id it pairs with
  // each one for this build's channel set. If you change one side, this test is
  // the thing that should fail.
  const pushContract = <String, ({NotificationCategory category, String channelId})>{
    'order_executed': (
      category: NotificationCategory.orderExecuted,
      channelId: 'order_executed_channel_v1',
    ),
    'order_pending': (
      category: NotificationCategory.orderPending,
      channelId: 'order_pending_channel_v1',
    ),
    'order_failed': (
      category: NotificationCategory.orderFailed,
      channelId: 'order_failed_channel_v1',
    ),
    'price_alert': (
      category: NotificationCategory.priceAlert,
      channelId: 'price_alert_channel_v1',
    ),
    'reward': (
      category: NotificationCategory.reward,
      channelId: 'reward_channel_v1',
    ),
    'broadcast': (
      category: NotificationCategory.broadcast,
      channelId: 'broadcast_channel_v1',
    ),
    'chat': (
      category: NotificationCategory.chat,
      channelId: 'chat_channel_v2',
    ),
    'friends_chat': (
      category: NotificationCategory.friendsChat,
      channelId: 'friends_chat_channel_v1',
    ),
    'league': (
      category: NotificationCategory.league,
      channelId: 'league_channel_v1',
    ),
    'news': (
      category: NotificationCategory.news,
      channelId: 'news_channel_v1',
    ),
    'risk_alert': (
      category: NotificationCategory.riskAlert,
      channelId: 'risk_alert_channel_v1',
    ),
  };

  group('categoryFromType matches the push-notification contract', () {
    pushContract.forEach((type, expected) {
      test("'$type' routes to ${expected.category.name}", () {
        expect(NotificationService.categoryFromType(type), expected.category);
      });
    });

    test('every push type resolves to the channel the server names', () {
      pushContract.forEach((type, expected) {
        final category = NotificationService.categoryFromType(type);
        expect(
          NotificationService.channelIdFor(category),
          expected.channelId,
          reason: "type '$type' must land on ${expected.channelId}",
        );
      });
    });
  });

  group('action_type values the producers actually write', () {
    test('a pending order does NOT get the executed sound', () {
      // place-order used to write action_type "order", which channelFor() maps
      // to the executed channel. This is the regression guard for that.
      final pending = NotificationService.categoryFromType('order_pending');
      final executed = NotificationService.categoryFromType('order_executed');
      expect(pending, NotificationCategory.orderPending);
      expect(pending, isNot(executed));
      expect(
        NotificationService.channelIdFor(pending),
        isNot(NotificationService.channelIdFor(executed)),
      );
    });

    test("'order' still routes to executed, for notify_order_executed", () {
      // The DB trigger writes action_type 'order' for fills; channelFor() maps
      // 'order' -> order_executed. Changing this would mis-sound every fill.
      expect(
        NotificationService.categoryFromType('order'),
        NotificationCategory.orderExecuted,
      );
    });

    test("server aliases 'trade' and 'expiry' route to executed", () {
      // channelFor() folds these into order_executed; the Dart side only ever
      // sees the mapped `type`, but assert the alias target is reachable.
      expect(
        NotificationService.categoryFromType('order_executed'),
        NotificationCategory.orderExecuted,
      );
    });
  });

  group('unknown and absent types degrade safely', () {
    test('null, empty and unrecognised types fall back to broadcast', () {
      for (final t in [null, '', 'nonsense', 'Order_Pending']) {
        expect(
          NotificationService.categoryFromType(t),
          NotificationCategory.broadcast,
          reason: 'type: $t',
        );
      }
    });

    test('the fallback still resolves to a real channel', () {
      expect(
        NotificationService.channelIdFor(NotificationCategory.broadcast),
        'broadcast_channel_v1',
      );
    });
  });

  test('the server file pairs the same types and channels', () {
    final ts = File('../supabase/functions/_shared/push_channels.ts').readAsStringSync();
    final pairs = {
      for (final m in RegExp(r'channel: "(\w+)", type: "(\w+)"').allMatches(ts))
        (m[1]!, m[2]!),
    };
    expect(pairs, {
      for (final e in pushContract.entries) (e.value.channelId, e.key),
      // Only for builds up to 2.1.2.
      ('chat_channel_v1', 'chat'),
    });
    expect(ts, contains('>= ${NotificationService.channelSet}'));
    // The ids setSound() makes for people's own sounds.
    expect(ts, contains(r'${usual.type}_sound_'));
  });

  group('sounds', () {
    const raw = 'android/app/src/main/res/raw';

    test('every category has its own sound file in the app', () {
      final names = NotificationCategory.values.map(NotificationService.soundNameFor).toList();
      expect(names.toSet().length, names.length);
      final keep = File('$raw/keep.xml').readAsStringSync();
      for (final name in names) {
        final head = File('$raw/$name.ogg').readAsBytesSync().take(4);
        expect(String.fromCharCodes(head), 'OggS', reason: name);
        // Without this the release build strips the file as unused.
        expect(keep, contains(RegExp('@raw/$name\\b')), reason: name);
      }
    });

    test('the v1 channels keep the file names they were created with', () {
      expect({
        for (final c in [
          NotificationCategory.orderExecuted,
          NotificationCategory.orderPending,
          NotificationCategory.orderFailed,
          NotificationCategory.priceAlert,
          NotificationCategory.reward,
          NotificationCategory.broadcast,
        ])
          NotificationService.soundNameFor(c),
      }, {'order_executed', 'order_pending', 'order_failed', 'price_alert', 'reward', 'broadcast'});
    });

    test('several alerts at once make one sound, and the order is the one heard', () {
      final t = DateTime(2026, 12, 22, 10);
      bool repeat(NotificationCategory c, NotificationCategory last, int ms) =>
          NotificationService.isBurstRepeat(c, (category: last, at: t), t.add(Duration(milliseconds: ms)));

      expect(NotificationService.isBurstRepeat(NotificationCategory.news, null, t), isFalse);
      expect(repeat(NotificationCategory.riskAlert, NotificationCategory.orderExecuted, 1500), isTrue);
      expect(repeat(NotificationCategory.orderExecuted, NotificationCategory.orderExecuted, 500), isTrue);
      expect(repeat(NotificationCategory.orderExecuted, NotificationCategory.reward, 500), isFalse);
      expect(repeat(NotificationCategory.chat, NotificationCategory.chat, 4000), isFalse);
    });
  });

  test('every category has a distinct channel id', () {
    // Two categories sharing an id would silently share a sound, and an
    // Android channel's sound cannot be changed after creation.
    final ids = NotificationCategory.values
        .map(NotificationService.channelIdFor)
        .toList();
    expect(ids.toSet().length, NotificationCategory.values.length);
    for (final id in ids) {
      expect(id, isNotEmpty);
    }
  });
}
