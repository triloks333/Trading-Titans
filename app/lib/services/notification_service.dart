import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../screens/main/notifications_screen.dart'
    show openNotificationCta, parseActionData;
import 'auth_service.dart' show AuthService;
import 'chat_service.dart';
import 'friend_chat_service.dart';
import 'churn_telemetry_service.dart';
import 'firebase_service.dart';
import 'notification_sounds.dart';

/// Classifies a notification so it can be mapped to a dedicated Android
/// channel and an iOS sound file. [broadcast] is the designated default category
/// (R1.1, R1.3).
enum NotificationCategory {
  orderExecuted,
  orderPending,
  orderFailed,
  priceAlert,
  broadcast, // default
  reward,
  chat,
  friendsChat,
  league,
  news,
  riskAlert,
}

/// Per-category configuration mapping a [NotificationCategory] to its Android
/// channel identity and the base name of its sound asset (R1.2, R5.1).
///
/// [soundName] is the base file name without extension; it resolves to an
/// Android raw resource and an iOS `<soundName>.caf` bundled file.
class _CategoryConfig {
  /// FCM `data.type`, as `channelFor()` in `_shared/push_channels.ts` sends it.
  final String type;
  final String androidChannelId;
  final String androidChannelName;
  final String androidChannelDescription;
  final String soundName;

  /// The channel this category used before it had its own. A new channel copies
  /// its importance and sound on/off, so someone who had silenced it in phone
  /// settings stays silenced.
  final String? replacesChannelId;

  const _CategoryConfig({
    required this.type,
    required this.androidChannelId,
    required this.androidChannelName,
    required this.androidChannelDescription,
    required this.soundName,
    this.replacesChannelId,
  });
}

/// Outcome of a [NotificationService.showNotification] call. Communicates
/// success/failure to call sites without throwing (R2.5, R2.6).
class ShowNotificationResult {
  /// False only when the call was rejected due to invalid input.
  final bool posted;

  /// True when the requested category was unmapped and the default was used.
  final bool usedFallbackCategory;

  /// Human-readable reason naming the offending parameter/category, if any.
  final String? error;

  const ShowNotificationResult({
    required this.posted,
    this.usedFallbackCategory = false,
    this.error,
  });
}

/// Phone settings that win over the sound chosen in the app.
enum PhoneOverride { off, silenced, changed }

/// One row of Settings > Notification sounds.
class AlertSound {
  const AlertSound({
    required this.category,
    required this.name,
    required this.description,
    required this.choice,
    required this.isOriginal,
    this.override,
  });

  final NotificationCategory category;
  final String name;
  final String description;
  final SoundChoice choice;
  final bool isOriginal;
  final PhoneOverride? override;
}

class NotificationService {
  NotificationService._internal();
  static final NotificationService instance = NotificationService._internal();
  factory NotificationService() => instance;

  StreamSubscription<String>? _tokenRefreshSubscription;
  final FlutterLocalNotificationsPlugin _notificationsPlugin = FlutterLocalNotificationsPlugin();
  bool _isLocalInitialized = false;

  /// Guards against re-creating channels more than once per process (R4.3).
  bool _channelsEnsured = false;

  static const String _oldChatChannelId = 'chat_channel_v1';

  /// Which set of Android channels this build has, saved with the push token so
  /// the server only names channels that exist on the phone. 1 is every build up
  /// to 2.1.2; 2 adds chat v2, league, news and risk alerts; 3 adds friends chat.
  /// Raise it, and teach `_shared/push_channels.ts` the new set, whenever a channel id is added.
  static const int channelSet = 3;

  /// The sounds chosen on this phone, by [_CategoryConfig.type]. Each has its own
  /// channel, which replaces the category's usual one.
  Map<String, SoundPick> _picks = {};

  /// Saving the token and changing a sound both write the phone's channels to the
  /// server, so they take turns.
  Future<void>? _busy;
  Future<T> _inTurn<T>(Future<T> Function() work) async {
    while (_busy != null) {
      await _busy;
    }
    final done = Completer<void>();
    _busy = done.future;
    try {
      return await work();
    } finally {
      _busy = null;
      done.complete();
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android => _notificationsPlugin
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// True once every channel of [channelSet] is on the phone.
  bool _channelSetReady = false;

  /// The default category applied when a caller does not specify one (R1.3).
  static const NotificationCategory _defaultCategory = NotificationCategory.broadcast;

  /// Total mapping from every [NotificationCategory] to its channel/sound
  /// configuration. Channel ids are versioned (`*_channel_v1`) because an
  /// Android channel's sound is immutable after creation (R1.2, R4.4, R5.1).
  ///
  /// What a channel stores is the sound's file NAME. The v1 channels were created
  /// before the files existed, so adding `res/raw/<soundName>.ogg` under those
  /// same names gives them their sound on phones that already have the channel.
  /// Do not rename those files. `scripts/sounds/` builds them.
  ///
  /// To add a kind of alert: an enum value, an entry here, its sound in
  /// `scripts/sounds/`, [channelSet], and `_shared/push_channels.ts`. The sound
  /// settings screen and people's own sounds pick it up from this map.
  static const Map<NotificationCategory, _CategoryConfig> _categoryConfig = {
    NotificationCategory.orderExecuted: _CategoryConfig(
      type: 'order_executed',
      androidChannelId: 'order_executed_channel_v1',
      androidChannelName: 'Order Executed',
      androidChannelDescription: 'Notifications for executed orders',
      soundName: 'order_executed',
    ),
    NotificationCategory.orderPending: _CategoryConfig(
      type: 'order_pending',
      androidChannelId: 'order_pending_channel_v1',
      androidChannelName: 'Order Pending',
      androidChannelDescription: 'Notifications for pending orders',
      soundName: 'order_pending',
    ),
    NotificationCategory.orderFailed: _CategoryConfig(
      type: 'order_failed',
      androidChannelId: 'order_failed_channel_v1',
      androidChannelName: 'Order Failed',
      androidChannelDescription: 'Notifications for failed orders',
      soundName: 'order_failed',
    ),
    NotificationCategory.priceAlert: _CategoryConfig(
      type: 'price_alert',
      androidChannelId: 'price_alert_channel_v1',
      androidChannelName: 'Price Alerts',
      androidChannelDescription: 'Notifications for price alerts',
      soundName: 'price_alert',
    ),
    NotificationCategory.broadcast: _CategoryConfig(
      type: 'broadcast',
      androidChannelId: 'broadcast_channel_v1',
      androidChannelName: 'Announcements',
      androidChannelDescription: 'General announcements and broadcasts',
      soundName: 'broadcast',
    ),
    NotificationCategory.reward: _CategoryConfig(
      type: 'reward',
      androidChannelId: 'reward_channel_v1',
      androidChannelName: 'Rewards',
      androidChannelDescription: 'Notifications for rewards',
      soundName: 'reward',
    ),
    NotificationCategory.chat: _CategoryConfig(
      type: 'chat',
      // v1 was created with the 'broadcast' sound, which can never change.
      androidChannelId: 'chat_channel_v2',
      androidChannelName: 'Titans Room',
      androidChannelDescription: 'Notifications for Titans Room chat messages',
      soundName: 'chat',
      replacesChannelId: _oldChatChannelId,
    ),
    NotificationCategory.friendsChat: _CategoryConfig(
      type: 'friends_chat',
      androidChannelId: 'friends_chat_channel_v1',
      androidChannelName: 'Friends Chat',
      androidChannelDescription: 'Messages from your friends',
      soundName: 'friends_chat',
      replacesChannelId: 'chat_channel_v2',
    ),
    NotificationCategory.league: _CategoryConfig(
      type: 'league',
      androidChannelId: 'league_channel_v1',
      androidChannelName: 'Titans Cup & League',
      androidChannelDescription: 'Titans Cup and league updates',
      soundName: 'league',
      replacesChannelId: 'broadcast_channel_v1',
    ),
    NotificationCategory.news: _CategoryConfig(
      type: 'news',
      androidChannelId: 'news_channel_v1',
      androidChannelName: 'News',
      androidChannelDescription: 'Market news',
      soundName: 'news',
      replacesChannelId: 'broadcast_channel_v1',
    ),
    NotificationCategory.riskAlert: _CategoryConfig(
      type: 'risk_alert',
      androidChannelId: 'risk_alert_channel_v1',
      androidChannelName: 'Risk Alerts',
      androidChannelDescription: 'Warnings about your balance and positions',
      soundName: 'risk_alert',
      replacesChannelId: 'broadcast_channel_v1',
    ),
  };

  Future<void> _initLocalNotifications() async {
    if (_isLocalInitialized) return;

    // Not the launcher icon: that is adaptive, and an adaptive icon in the status
    // bar crashes the system UI on Android 8.0.
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@drawable/ic_notification');

    const DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    const InitializationSettings initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );

    await _notificationsPlugin.initialize(
      settings: initializationSettings,
      // Covers the foreground case only. A push that arrives while the app is
      // open is posted by us as a local notification (see the onMessage handler),
      // so the OS routes its tap here rather than through FirebaseMessaging.
      onDidReceiveNotificationResponse: (response) async {
        if (response.actionId == 'chat_reply') {
          final replyText = response.input;
          if (replyText != null && replyText.trim().isNotEmpty) {
            try {
              final replyTo = chatMessageIdFrom(response.payload);
              if (isFriendsChat(response.payload)) {
                final chat = await FriendChatService.instance.chatIdFor(parseActionData(response.payload));
                if (chat != null) {
                  await FriendChatService.instance.sendText(chat, replyText.trim(), replyToId: replyTo);
                }
              } else {
                await ChatService.instance.sendText(replyText.trim(), replyToId: replyTo);
              }
            } catch (e) {
              debugPrint('Direct reply error: $e');
            }
          }
          return;
        }
        if (response.actionId == 'chat_mark_read') {
          final id = response.id;
          if (id != null) {
            await _notificationsPlugin.cancel(id: id);
          }
          return;
        }
        if (response.actionId == 'chat_mute_8h') {
          if (isFriendsChat(response.payload)) {
            try {
              final chat = await FriendChatService.instance.chatIdFor(parseActionData(response.payload));
              if (chat != null) await FriendChatService.instance.mute(chat, const Duration(hours: 8));
            } catch (e) {
              debugPrint('Mute friends chat error: $e');
            }
          } else {
            await ChatService.muteNotificationsFor(const Duration(hours: 8));
          }
          final id = response.id;
          if (id != null) {
            await _notificationsPlugin.cancel(id: id);
          }
          return;
        }
        openPushTarget(response.payload);
      },
    );

    _isLocalInitialized = true;

    // Create one Android channel per category once the plugin is ready (R4).
    await _ensureChannels();
  }

  /// Creates one Android [AndroidNotificationChannel] per [NotificationCategory]
  /// the first time it runs, then no-ops on subsequent calls (R4.1).
  ///
  /// Existing channels (matched by id) are reused without mutation, since an
  /// Android channel's sound is immutable after creation (R4.3, R4.4). Each
  /// channel creation is isolated in its own try/catch so a single failure does
  /// not abort the loop (R4.6); on a sound-resolution failure the channel is
  /// recreated with the platform default sound as a best-effort fallback
  /// (R5.2). On non-Android platforms this returns early.
  Future<void> _ensureChannels() async {
    if (_channelsEnsured) return;

    final android = _android;
    if (android == null) {
      // Non-Android platform; nothing to create.
      _channelsEnsured = true;
      return;
    }

    // Collect the ids of channels that already exist so we can skip them
    // (reuse, do not recreate or mutate — R4.3).
    final Map<String, AndroidNotificationChannel> existingChannels = {};
    try {
      final existing = await android.getNotificationChannels();
      if (existing != null) {
        for (final channel in existing) {
          existingChannels[channel.id] = channel;
        }
      }
    } catch (e) {
      debugPrint('Failed to query existing notification channels: $e');
    }

    _picks = await NotificationSounds.instance.load();
    unawaited(NotificationSounds.instance.prune(_picks.values));

    var allReady = true;
    for (final entry in _categoryConfig.entries) {
      final config = entry.value;

      final pick = _picks[config.type];
      if (pick != null) {
        if (existingChannels.containsKey(pick.channelId)) continue;
        try {
          await _createPickedChannel(config, pick, null);
          continue;
        } catch (e) {
          debugPrint('Failed to recreate channel ${pick.channelId}: $e');
          _picks.remove(config.type);
        }
      }

      // Skip channels that already exist (R4.3).
      if (existingChannels.containsKey(config.androidChannelId)) {
        continue;
      }

      final replaced = existingChannels[config.replacesChannelId];
      final importance = replaced?.importance ?? Importance.max;
      final playSound = replaced?.playSound ?? true;

      final AndroidNotificationChannel channel = AndroidNotificationChannel(
        config.androidChannelId,
        config.androidChannelName,
        description: config.androidChannelDescription,
        importance: importance,
        playSound: playSound,
        sound: RawResourceAndroidNotificationSound(config.soundName),
      );

      // Each channel creation is isolated so one failure does not abort the
      // loop (R4.6).
      try {
        await android.createNotificationChannel(channel);
      } catch (e) {
        debugPrint(
            'Failed to create channel ${config.androidChannelId} with custom '
            'sound: $e');
        // Best-effort: retry without a custom sound so the category still has a
        // usable channel using the platform default sound (R5.2).
        try {
          final AndroidNotificationChannel fallbackChannel =
              AndroidNotificationChannel(
            config.androidChannelId,
            config.androidChannelName,
            description: config.androidChannelDescription,
            importance: importance,
            playSound: playSound,
          );
          await android.createNotificationChannel(fallbackChannel);
        } catch (e2) {
          allReady = false;
          debugPrint(
              'Failed to create fallback channel '
              '${config.androidChannelId}: $e2');
        }
      }
    }

    _channelSetReady = allReady;
    _channelsEnsured = true;
  }

  /// A channel for the sound chosen on this phone. Copies what the person set on
  /// [current] in phone settings (pop-up, vibration), but not its sound.
  Future<void> _createPickedChannel(
          _CategoryConfig config, SoundPick pick, AndroidNotificationChannel? current) async =>
      _android?.createNotificationChannel(AndroidNotificationChannel(
        pick.channelId,
        config.androidChannelName,
        description: config.androidChannelDescription,
        importance: current?.importance ?? Importance.max,
        enableVibration: current?.enableVibration ?? true,
        playSound: pick.choice.source != SoundSource.silent,
        sound: pick.choice.android,
      ));

  /// Every kind of alert with the sound it makes on this phone now.
  Future<List<AlertSound>> alertSounds() async {
    await _initLocalNotifications();
    final channels = {
      for (final c in await _android?.getNotificationChannels() ?? const <AndroidNotificationChannel>[]) c.id: c,
    };
    return [
      for (final MapEntry(key: category, value: config) in _categoryConfig.entries)
        AlertSound(
          category: category,
          name: config.androidChannelName,
          description: config.androidChannelDescription,
          choice: _choiceFor(config),
          isOriginal: _choiceFor(config).sameSound(_originalFor(config)),
          override: _overrideIn(channels[_channelIdNow(config)], _choiceFor(config)),
        ),
    ];
  }

  Future<bool> alertsAllowed() async => await _android?.areNotificationsEnabled() ?? true;

  static SoundChoice originalSoundFor(NotificationCategory category) => _originalFor(_categoryConfig[category]!);

  static SoundChoice _originalFor(_CategoryConfig config) =>
      SoundChoice(SoundSource.library, 'Original', config.soundName);

  SoundChoice _choiceFor(_CategoryConfig config) => _picks[config.type]?.choice ?? _originalFor(config);

  String _channelIdNow(_CategoryConfig config) => _picks[config.type]?.channelId ?? config.androidChannelId;

  /// What phone settings say instead of [choice]; they always win over the app.
  static PhoneOverride? _overrideIn(AndroidNotificationChannel? channel, SoundChoice choice) {
    if (channel == null) return null;
    if (channel.importance == Importance.none) return PhoneOverride.off;
    if (channel.importance.value < Importance.defaultImportance.value) return PhoneOverride.silenced;
    if (choice.source == SoundSource.silent) return channel.playSound ? PhoneOverride.changed : null;
    if (!channel.playSound) return PhoneOverride.silenced;
    if (choice.source == SoundSource.phoneDefault) return null;
    return channel.sound?.sound == choice.value ? null : PhoneOverride.changed;
  }

  /// Puts [choice] on [category], on this phone only. False when it could not be
  /// saved (no connection); the old sound then stays.
  ///
  /// The server is told the new channel before the old one goes, because while the
  /// app is closed Android plays the sound of whichever channel the push names.
  Future<bool> setSound(NotificationCategory category, SoundChoice choice) async {
    await _initLocalNotifications();
    return _inTurn(() async {
      final config = _categoryConfig[category]!;
      final android = _android;
      if (android == null) return false;

      final pick = SoundPick(choice,
          '${config.type}_sound_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}');
      final picks = {..._picks, config.type: pick};
      try {
        final oldId = _channelIdNow(config);
        final channels = await android.getNotificationChannels() ?? const [];
        await _createPickedChannel(config, pick, channels.where((c) => c.id == oldId).firstOrNull);
        final token = await readToken();
        if (token == null || !await saveToken(token, picks)) {
          await android.deleteNotificationChannel(channelId: pick.channelId);
          return false;
        }
      } catch (e) {
        debugPrint('Could not change the ${config.type} sound: $e');
        try {
          await android.deleteNotificationChannel(channelId: pick.channelId);
        } catch (_) {}
        return false;
      }
      _picks = picks;
      await NotificationSounds.instance.save(picks);
      await _deleteUnusedChannels();
      await NotificationSounds.instance.prune(picks.values);
      return true;
    });
  }

  /// Removes our channels no push will name any more, so phone settings do not list
  /// an alert twice. Only after the server has the current ones.
  Future<void> _deleteUnusedChannels() async {
    try {
      final android = _android;
      final inUse = {for (final c in _categoryConfig.values) _channelIdNow(c)};
      final ours = {_oldChatChannelId, for (final c in _categoryConfig.values) c.androidChannelId};
      for (final c in await android?.getNotificationChannels() ?? const <AndroidNotificationChannel>[]) {
        if (inUse.contains(c.id)) continue;
        if (ours.contains(c.id) || c.id.contains('_sound_')) {
          await android!.deleteNotificationChannel(channelId: c.id);
        }
      }
    } catch (e) {
      debugPrint('Could not tidy up notification channels: $e');
    }
  }

  /// [askPermission] false skips the OS prompt: a brand-new guest is asked after
  /// their first trade (onboarding), when the alert has an obvious purpose.
  Future<void> setup({bool askPermission = true}) async {
    assert(
      _categoryConfig.length == NotificationCategory.values.length,
      '_categoryConfig must have exactly one entry per NotificationCategory',
    );

    // Web has no flutter_local_notifications implementation, and browser push
    // would additionally need a service worker plus a VAPID key. Everything
    // below this line is therefore mobile-only.
    //
    // Nothing is lost in-app: the notifications *list* is read from the
    // public.notifications table, so a web user still sees every alert. Only the
    // OS-level tray push is absent.
    //
    // The Firebase guard below would already stop the FCM half of this method on
    // web (Firebase.initializeApp() has no options for web, so it self-disables
    // and isInitialized stays false), but _initLocalNotifications() runs ahead
    // of it and would throw MissingPluginException.
    if (kIsWeb) {
      debugPrint('Skipping Notification Service setup: not supported on web.');
      return;
    }

    await _initLocalNotifications();

    if (!FirebaseService.instance.isInitialized) {
      debugPrint('Skipping Notification Service setup: Firebase not initialized.');
      return;
    }

    try {
      final messaging = FirebaseMessaging.instance;

      // 1. Request permissions (especially on iOS)
      final settings = askPermission
          ? await messaging.requestPermission(
        alert: true,
        announcement: false,
        badge: true,
        carPlay: false,
        criticalAlert: false,
              provisional: false,
              sound: true,
            )
          : await messaging.getNotificationSettings();

      if (settings.authorizationStatus == AuthorizationStatus.authorized) {
        debugPrint('User granted push notification permissions.');
      } else {
        debugPrint('User declined or restricted push notification permissions.');
      }

      // 2. Fetch and register initial token
      final token = await messaging.getToken();
      if (token != null) {
        await _registerToken(token);
      }

      // 3. Configure token rotation listener
      _tokenRefreshSubscription?.cancel();
      _tokenRefreshSubscription = messaging.onTokenRefresh.listen((newToken) {
        _registerToken(newToken);
      });

      // 4. Foreground push handler: when a push arrives while the app is open,
      // Android/iOS do NOT show it in the tray automatically — they deliver it
      // here. Post it as a local notification so EVERY push appears in the
      // system tray regardless of app state. (Background/terminated pushes are
      // shown automatically by the OS.)
      FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
        final notif = message.notification;
        final data = message.data;
        final title = (notif?.title ?? data['title'] ?? '').trim();
        final body = (notif?.body ?? data['body'] ?? '').trim();
        if (title.isEmpty && body.isEmpty) return;

        final category = categoryFromType(data['type']);
        String? chatId;
        // The server already skips people who muted the chat, so only "is it on
        // screen" is left to check. The list shows new messages itself.
        if (isFriendsChat(data)) {
          chatId = await FriendChatService.instance.chatIdFor(data);
          final open = FriendChatService.openChatId;
          if (open == null ? FriendChatService.isListOpen : open == chatId) return;
          unawaited(FriendChatService.instance.refreshBadge());
        } else if (category == NotificationCategory.chat) {
          final isEveryone = data['is_everyone'] == 'true' ||
              data['is_everyone'] == true ||
              data['tag'] == '@everyone';
          if (ChatService.isChatRoomActive) {
            debugPrint('Suppressing chat notification: user is active in chatroom.');
            return;
          }
          if (!isEveryone && await ChatService.isChatMuted()) {
            debugPrint('Suppressing chat notification: chat is muted.');
            return;
          }
        }

        // The balance warning a trade can trigger lands just before or after the
        // order's own alert. Let the order go first.
        if (category == NotificationCategory.riskAlert) {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
        }

        final now = DateTime.now();
        final silent = isBurstRepeat(category, _lastSounded, now);
        if (!silent) _lastSounded = (category: category, at: now);

        showNotification(
          silent: silent,
          id: (message.messageId ?? DateTime.now().microsecondsSinceEpoch.toString()).hashCode,
          title: title.isEmpty ? 'Trading Titans' : title,
          body: body,
          category: category,
          // Carried through so the tap can route. Without it, a push that landed
          // while the app was open would open nothing when tapped.
          payload: jsonEncode({...data, 'chat_id': ?chatId}),
        );
      });

      // 5. Tap handling. Two separate paths, and both are needed:
      //   - onMessageOpenedApp fires when the app was in the BACKGROUND and the
      //     OS-drawn notification is tapped.
      //   - getInitialMessage covers a TERMINATED app: the tap is what launched
      //     the process, so there is no stream event to listen for, only this one
      //     message waiting to be collected.
      // The foreground case is the local-notification callback in
      // _initLocalNotifications.
      FirebaseMessaging.onMessageOpenedApp.listen((message) {
        ChurnTelemetryService.instance.markLaunchFromNotification();
        openPushTarget(message.data);
      });
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) {
        ChurnTelemetryService.instance.markLaunchFromNotification();
        openPushTarget(initial.data);
      }

    } catch (e) {
      debugPrint('Error setting up Notification Service: $e');
    }
  }

  /// The last alert that made a sound while the app was open.
  ({NotificationCategory category, DateTime at})? _lastSounded;

  static const _orderCategories = {
    NotificationCategory.orderExecuted,
    NotificationCategory.orderPending,
    NotificationCategory.orderFailed,
  };

  /// Whether an alert arrives so soon after another that it should be shown
  /// without a sound. One trade can send an order, a risk and a reward alert in
  /// the same second. An order is still heard after anything but another order.
  @visibleForTesting
  static bool isBurstRepeat(NotificationCategory category,
      ({NotificationCategory category, DateTime at})? last, DateTime now) {
    if (last == null || now.difference(last.at).abs() >= const Duration(seconds: 3)) {
      return false;
    }
    return !_orderCategories.contains(category) ||
        _orderCategories.contains(last.category);
  }

  /// Whether a push, or the payload of the alert drawn for it, is from Friends
  /// chat rather than the Titans Room. Goes by the tag, because the type it
  /// arrives with depends on the app build.
  @visibleForTesting
  static bool isFriendsChat(Object? payloadOrData) =>
      parseActionData(payloadOrData)?['tag'] == 'friends_chat';

  /// The chat message a push is about, so the tray's Reply button answers it.
  @visibleForTesting
  static String? chatMessageIdFrom(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    try {
      final data = jsonDecode(payload);
      final id = data is Map ? data['message_id'] : null;
      return id is String && id.isNotEmpty ? id : null;
    } catch (_) {
      return null;
    }
  }

  /// Opens whatever a tapped notification pointed at.
  ///
  /// Takes either an FCM `data` map or a local-notification payload string —
  /// [parseActionData] already accepts both and returns null on anything
  /// unusable, which is exactly this job and is already covered by tests.
  ///
  /// The FCM `data` map deliberately reuses `action_data`'s key names
  /// (`cta_route`, `cta_url`, ...), so it can be handed straight to the same
  /// allow-list the in-app button uses instead of inventing a second routing
  /// contract. `fallbackToList: true` because a push tap has no notification list
  /// on screen, so an absent or unrecognised route should open the list rather
  /// than swallow the tap.
  ///
  /// Silently gives up when there is no navigator yet: a tap that launched the
  /// process can arrive before the first frame, and a dropped deep link is a much
  /// better outcome than a crash on startup.
  static void openPushTarget(Object? payloadOrData) {
    final context = AuthService.navigatorKey.currentContext;
    if (context == null) {
      debugPrint('openPushTarget: no navigator yet, ignoring tap');
      return;
    }
    openNotificationCta(context, parseActionData(payloadOrData),
        fallbackToList: true);
  }

  @visibleForTesting
  Future<String?> Function() readToken = () => FirebaseMessaging.instance.getToken();

  @visibleForTesting
  late Future<bool> Function(String token, Map<String, SoundPick> picks) saveToken = _saveToken;

  Future<void> _registerToken(String token) => _inTurn(() async {
        if (await saveToken(token, _picks) && _channelSetReady) await _deleteUnusedChannels();
      });

  /// Tells the server about this phone. True when it also took the channels the
  /// phone has, so pushes will name them.
  Future<bool> _saveToken(String token, Map<String, SoundPick> picks) async {
    final supabase = Supabase.instance.client;
    final user = supabase.auth.currentUser;
    if (user == null) {
      debugPrint('User not signed in. Skipping token sync.');
      return false;
    }

    final row = {
      'user_id': user.id,
      'token': token,
      'platform': Platform.isIOS ? 'ios' : 'android',
      'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      'is_active': true,
    };
    final claimsChannelSet = Platform.isAndroid && _channelSetReady;
    final channels = {
      if (claimsChannelSet) 'channel_set': channelSet,
      if (Platform.isAndroid) 'sound_channels': {for (final e in picks.entries) e.key: e.value.channelId},
    };

    try {
      await supabase.from('push_tokens').upsert({...row, ...channels}, onConflict: 'token');
      debugPrint('Push token registered successfully.');
      return Platform.isAndroid;
    } on PostgrestException catch (e) {
      // The server may not have the newest column yet. The token matters more:
      // without it there are no pushes at all.
      debugPrint('Push token save refused ($e); retrying without channels');
      for (final fewer in [if (claimsChannelSet) {'channel_set': channelSet}, const <String, Object>{}]) {
        try {
          await supabase.from('push_tokens').upsert({...row, ...fewer}, onConflict: 'token');
          break;
        } catch (e2) {
          debugPrint('Failed to save push token to database: $e2');
        }
      }
    } catch (e) {
      debugPrint('Failed to save push token to database: $e');
    }
    return false;
  }

  /// Posts a local notification using the channel/sound mapped to [category].
  ///
  /// Validates required input: an empty/whitespace [title] or [body] is
  /// rejected and nothing is posted (R2.6). When [category] resolves to no
  /// configuration, the [_defaultCategory] mapping is used and the result
  /// flags the fallback (R1.5, R2.5). The [id], [title], and [body] are passed
  /// through unchanged (R2.4). Absent or wrong-format sound assets never
  /// surface an error to the caller; the platform default sound is used and the
  /// post still completes (R5.3, R5.4).
  /// [payload] is opaque to this method and handed back by the OS when the
  /// notification is tapped. Optional, so existing callers that post a purely
  Future<ShowNotificationResult> showNotification({
    required int id,
    required String title,
    required String body,
    NotificationCategory category = NotificationCategory.broadcast,
    String? payload,
    bool silent = false,
  }) async {
    // Validate required input (R2.6). Reject and post nothing.
    if (title.trim().isEmpty) {
      return const ShowNotificationResult(posted: false, error: 'missing title');
    }
    if (body.trim().isEmpty) {
      return const ShowNotificationResult(posted: false, error: 'missing body');
    }

    await _initLocalNotifications();

    // Resolve config; fall back to the default category when unmapped (R1.4,
    // R1.5, R2.5).
    var usedFallbackCategory = false;
    String? error;
    var config = _categoryConfig[category];
    if (config == null) {
      usedFallbackCategory = true;
      error = 'unrecognized category: ${category.name}';
      config = _categoryConfig[_defaultCategory];
    }
    // _categoryConfig is total over the enum, so the default always resolves.
    final resolved = config!;
    final channelId = _channelIdNow(resolved);
    final choice = _choiceFor(resolved);
    final tag = isChat(category) ? chatAlertTag(parseActionData(payload)) : null;

    final List<AndroidNotificationAction>? chatActions = isChat(category)
        ? const [
            AndroidNotificationAction(
              'chat_reply',
              'Reply',
              inputs: [
                AndroidNotificationActionInput(
                  label: 'Type a reply...',
                ),
              ],
            ),
            AndroidNotificationAction(
              'chat_mark_read',
              'Mark as read',
              cancelNotification: true,
            ),
            AndroidNotificationAction(
              'chat_mute_8h',
              'Mute 8h',
              cancelNotification: true,
            ),
          ]
        : null;

    final AndroidNotificationDetails androidDetails = AndroidNotificationDetails(
      channelId,
      resolved.androidChannelName,
      channelDescription: resolved.androidChannelDescription,
      importance: Importance.max,
      priority: Priority.high,
      playSound: choice.source != SoundSource.silent,
      sound: choice.android,
      silent: silent,
      ticker: 'ticker',
      actions: chatActions,
      tag: tag,
    );

    final DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: !silent,
      sound: '${resolved.soundName}.caf',
    );

    final NotificationDetails platformDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    // Post to the system tray. A missing/invalid custom sound resource makes
    // the plugin throw `invalid_sound`, which would otherwise prevent the
    // notification from ever appearing in the tray. So on any failure we retry
    // once WITHOUT a custom sound (the channel's default sound is used), which
    // guarantees the notification is delivered (R5.3, R5.4).
    try {
      await _notificationsPlugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: platformDetails,
        payload: payload,
      );
    } catch (e) {
      debugPrint('showNotification: custom-sound post failed ($e); retrying with default sound');
      final AndroidNotificationDetails fallbackAndroid = AndroidNotificationDetails(
        channelId,
        resolved.androidChannelName,
        channelDescription: resolved.androidChannelDescription,
        importance: Importance.max,
        priority: Priority.high,
        silent: silent,
        ticker: 'ticker',
        actions: chatActions,
        tag: tag,
      );
      final DarwinNotificationDetails fallbackIos = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: !silent,
      );
      try {
        await _notificationsPlugin.show(
          id: id,
          title: title,
          body: body,
          notificationDetails: NotificationDetails(android: fallbackAndroid, iOS: fallbackIos),
          payload: payload,
        );
      } catch (e2) {
        debugPrint('showNotification: fallback post also failed: $e2');
        return ShowNotificationResult(posted: false, usedFallbackCategory: usedFallbackCategory, error: 'post failed: $e2');
      }
    }

    return ShowNotificationResult(
      posted: true,
      usedFallbackCategory: usedFallbackCategory,
      error: error,
    );
  }

  /// Names the chat a tray alert belongs to, so reading that chat can clear it.
  /// One per message, because Android replaces an alert that has the same tag.
  /// Alerts drawn while the app is closed get theirs from `chatAlertTag()` in
  /// `_shared/push_channels.ts`; the two must match.
  @visibleForTesting
  static String? chatAlertTag(Map<String, dynamic>? data) {
    final message = data?['message_id'], chat = data?['chat_id'];
    if (message is! String || message.isEmpty) return null;
    if (!isFriendsChat(data)) return '$_roomTag$message';
    return chat is String && chat.isNotEmpty ? '$_friendsTag$chat:$message' : null;
  }

  static const _friendsTag = 'friends_chat:';
  static const _roomTag = 'titans_room:';

  /// Clears a friend's or group's alerts from the tray, once its messages have
  /// been read. Other chats' and other kinds of alerts stay. An alert without a
  /// tag is matched by its title, which ends in the group's name or is the
  /// friend's.
  Future<void> clearFriendChatAlerts(String chatId, String name) async {
    final channel = _categoryConfig[NotificationCategory.friendsChat]!;
    await _clearAlerts((n) {
      final tag = n.tag ?? '';
      if (tag.startsWith(_friendsTag)) return tag.startsWith('$_friendsTag$chatId:');
      final data = parseActionData(n.payload);
      if (data?['chat_id'] != null) return data!['chat_id'] == chatId;
      final title = n.title ?? '';
      return n.channelId == _channelIdNow(channel) && (title == name || title.endsWith(' · $name'));
    });
  }

  /// Clears every Titans Room alert from the tray.
  Future<void> clearRoomAlerts() async {
    final room = _categoryConfig[NotificationCategory.chat]!;
    await _clearAlerts((n) {
      final tag = n.tag ?? '';
      if (tag.startsWith(_friendsTag) || isFriendsChat(n.payload)) return false;
      return tag.startsWith(_roomTag) ||
          parseActionData(n.payload)?['type'] == room.type ||
          {_channelIdNow(room), room.androidChannelId, _oldChatChannelId}.contains(n.channelId);
    });
  }

  Future<void> _clearAlerts(bool Function(ActiveNotification n) belongs) async {
    try {
      await _initLocalNotifications();
      for (final n in await _notificationsPlugin.getActiveNotifications()) {
        // iOS gives no id for an alert it drew itself, so those cannot be cleared here.
        final id = n.id;
        if (id != null && belongs(n)) await _notificationsPlugin.cancel(id: id, tag: n.tag);
      }
    } catch (e) {
      debugPrint('Could not clear read alerts: $e');
    }
  }

  /// The Android channel [category] has until someone picks another sound for it.
  ///
  /// Must stay identical to the ids `channelFor()` in the edge functions'
  /// `_shared/push_channels.ts` writes into `android.notification.channel_id`. If they drift,
  /// a background push lands on a channel the app never created and silently
  /// loses its custom sound.
  static String channelIdFor(NotificationCategory category) =>
      (_categoryConfig[category] ?? _categoryConfig[_defaultCategory]!)
          .androidChannelId;

  /// The `res/raw` file (without extension) [category] plays.
  @visibleForTesting
  static String soundNameFor(NotificationCategory category) =>
      _categoryConfig[category]!.soundName;

  /// Titans Room or friends chat.
  static bool isChat(NotificationCategory c) =>
      c == NotificationCategory.chat || c == NotificationCategory.friendsChat;

  /// Maps a push `data.type` value to a notification category for channel/sound
  /// selection. Unknown/absent types fall back to the default (broadcast).
  ///
  /// Load-bearing: now that the app no longer posts its own order and price-alert
  /// notifications, the sound is decided entirely by the chain
  /// `notifications.action_type` -> `channelFor()` in the push-notification edge
  /// function -> `data.type` -> here.
  static NotificationCategory categoryFromType(String? type) {
    if (type == 'order') return NotificationCategory.orderExecuted;
    for (final MapEntry(:key, :value) in _categoryConfig.entries) {
      if (value.type == type) return key;
    }
    return _defaultCategory;
  }

  void dispose() {
    _tokenRefreshSubscription?.cancel();
  }
}
