import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum SoundSource {
  /// One of ours, a `res/raw` file.
  library,

  /// A clip cut from audio on this phone, served by SoundClipProvider.
  phone,

  /// Whatever the phone uses for other apps.
  phoneDefault,
  silent,
}

/// A sound someone can put on an alert.
@immutable
class SoundChoice {
  const SoundChoice(this.source, this.title, [this.value]);
  static const phoneDefault = SoundChoice(SoundSource.phoneDefault, "Phone's default");
  static const silent = SoundChoice(SoundSource.silent, 'No sound');

  final SoundSource source;
  final String title;

  /// The `res/raw` name or the clip's content URI.
  final String? value;

  AndroidNotificationSound? get android => switch (source) {
        SoundSource.library => RawResourceAndroidNotificationSound(value),
        SoundSource.phone => UriAndroidNotificationSound(value!),
        _ => null,
      };

  bool sameSound(SoundChoice o) => source == o.source && value == o.value;
}

/// A choice in use, with the Android channel made for it. A channel's sound can
/// never change, so every choice gets a new channel.
@immutable
class SoundPick {
  const SoundPick(this.choice, this.channelId);
  final SoundChoice choice;
  final String channelId;

  Map<String, dynamic> toJson() => {
        'source': choice.source.name,
        'title': choice.title,
        'value': choice.value,
        'channel': channelId,
      };

  static SoundPick? fromJson(Object? json) {
    if (json is! Map) return null;
    final source = SoundSource.values.asNameMap()[json['source']];
    final channel = json['channel'], title = json['title'], value = json['value'];
    if (source == null || channel is! String || title is! String) return null;
    final needsValue = source == SoundSource.library || source == SoundSource.phone;
    if (needsValue && value is! String) return null;
    return SoundPick(SoundChoice(source, title, value is String ? value : null), channel);
  }
}

/// Audio picked from the phone, before it is cut.
typedef PhoneAudio = ({String uri, String title, Duration length});

/// Talks to NotificationSounds.kt, and keeps the choices on this phone. The server
/// only ever learns a channel id, never which sound or song it plays.
class NotificationSounds {
  NotificationSounds._() {
    _phone.setMethodCallHandler((call) async {
      if (call.method == 'stopped') playing.value = null;
    });
  }
  static final NotificationSounds instance = NotificationSounds._();

  static const _phone = MethodChannel('tt/notification_sounds');
  static const _prefsKey = 'notification_sound_picks';
  static const maxLength = Duration(seconds: 10);

  /// What is being played now: the [play] key, or null.
  final ValueNotifier<Object?> playing = ValueNotifier(null);

  @visibleForTesting
  static bool? supportedOverride;

  /// Android 8 on. iPhones need their own sound files and a server change first.
  Future<bool> supported() async {
    if (supportedOverride != null) return supportedOverride!;
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      return await _phone.invokeMethod<bool>('supported') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Null when the person backs out. Throws [PlatformException] when the file
  /// cannot be read as audio.
  Future<PhoneAudio?> pick({required bool tones}) async {
    final m = await _phone.invokeMapMethod<String, dynamic>('pick', {'tones': tones});
    if (m == null) return null;
    final title = (m['title'] as String?)?.trim() ?? '';
    return (
      uri: m['uri'] as String,
      title: title.isEmpty ? 'My sound' : title,
      length: Duration(milliseconds: (m['durationMs'] as num).toInt()),
    );
  }

  Future<void> playChoice(SoundChoice choice) => choice.source == SoundSource.silent
      ? stop()
      : _play(choice.value ?? choice.source, {
          if (choice.source == SoundSource.library) 'raw': choice.value,
          if (choice.source == SoundSource.phone) 'uri': choice.value,
        });

  Future<void> playPart(PhoneAudio audio, Duration start, Duration length) => _play(audio.uri,
      {'uri': audio.uri, 'startMs': start.inMilliseconds, 'lengthMs': length.inMilliseconds});

  Future<void> _play(Object key, Map<String, dynamic> args) async {
    try {
      // Replacing a sound reports the old one as stopped, so set the key after.
      await _phone.invokeMethod<void>('play', args);
      playing.value = key;
    } catch (e) {
      debugPrint('Could not play the sound: $e');
      playing.value = null;
    }
  }

  Future<void> stop() async {
    playing.value = null;
    try {
      await _phone.invokeMethod<void>('stop');
    } catch (_) {}
  }

  /// Cuts [length] from [start] and keeps it in the app. Throws when it cannot.
  Future<SoundChoice> saveClip(PhoneAudio audio, Duration start, Duration length) async {
    final uri = await _phone.invokeMethod<String>('saveClip',
        {'uri': audio.uri, 'startMs': start.inMilliseconds, 'lengthMs': length.inMilliseconds});
    return SoundChoice(SoundSource.phone, audio.title, uri!);
  }

  Future<void> openPhoneSettings() async {
    try {
      await _phone.invokeMethod<void>('openSettings');
    } catch (_) {}
  }

  /// The saved choices by alert type. A clip that is gone (the app's data was moved
  /// to another phone) is left out, so that alert goes back to its own sound.
  Future<Map<String, SoundPick>> load() async {
    final picks = <String, SoundPick>{};
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw == null) return picks;
      for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map<String, dynamic>).entries) {
        final pick = SoundPick.fromJson(value);
        if (pick == null) continue;
        if (pick.choice.source == SoundSource.phone &&
            await _phone.invokeMethod<bool>('clipExists', {'uri': pick.choice.value}) == false) {
          continue;
        }
        picks[key] = pick;
      }
    } catch (e) {
      debugPrint('Could not read notification sound choices: $e');
    }
    return picks;
  }

  Future<void> save(Map<String, SoundPick> picks) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode({for (final e in picks.entries) e.key: e.value.toJson()}));
  }

  /// Deletes clips no alert uses any more.
  Future<void> prune(Iterable<SoundPick> inUse) async {
    try {
      await _phone.invokeMethod<void>('prune', {
        'keep': [for (final p in inUse) if (p.choice.source == SoundSource.phone) p.choice.value],
      });
    } catch (_) {}
  }
}
