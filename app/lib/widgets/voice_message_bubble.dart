import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../services/friend_chat_service.dart';

/// Plays voice messages, one at a time across the whole chat.
class VoicePlayer extends ChangeNotifier {
  AudioPlayer? _player;
  final List<StreamSubscription<Object?>> _subs = [];

  /// The message playing or paused now.
  String? currentId;
  bool playing = false;
  bool loading = false;
  Duration position = Duration.zero;
  double speed = 1;
  bool _gone = false;

  AudioPlayer _ready() {
    final existing = _player;
    if (existing != null) return existing;
    final p = _player = AudioPlayer();
    _subs.add(p.onPositionChanged.listen((d) {
      position = d;
      _tell();
    }));
    _subs.add(p.onPlayerComplete.listen((_) {
      playing = false;
      position = Duration.zero;
      currentId = null;
      _tell();
    }));
    return p;
  }

  void _tell() {
    if (!_gone) notifyListeners();
  }

  /// Plays or pauses. Returns false when the recording could not be opened.
  Future<bool> toggle(FriendMessage m) async {
    if (loading) return true;
    final p = _ready();
    try {
      if (currentId == m.id) {
        playing ? await p.pause() : await p.resume();
        playing = !playing;
        _tell();
        return true;
      }
      loading = true;
      currentId = m.id;
      playing = false;
      position = Duration.zero;
      _tell();
      final url = await FriendChatService.instance.mediaUrl(m.mediaPath!);
      if (url == null || _gone) throw StateError('no link');
      // Recording can leave iOS on the quiet earpiece; this puts it back on the speaker.
      await p.setAudioContext(AudioContextConfig().build());
      await p.play(url.startsWith('file:')
          ? DeviceFileSource(Uri.parse(url).toFilePath(), mimeType: 'audio/mp4')
          : UrlSource(url, mimeType: 'audio/mp4'));
      await p.setPlaybackRate(speed);
      playing = true;
      return true;
    } catch (e) {
      debugPrint('VoicePlayer failed: $e');
      currentId = null;
      playing = false;
      return false;
    } finally {
      loading = false;
      _tell();
    }
  }

  Future<void> seek(Duration to) async {
    position = to;
    _tell();
    await _player?.seek(to);
  }

  Future<void> nextSpeed() async {
    speed = speed == 1 ? 1.5 : speed == 1.5 ? 2 : 1;
    _tell();
    await _player?.setPlaybackRate(speed);
  }

  Future<void> stop() async {
    if (currentId == null) return;
    currentId = null;
    playing = false;
    _tell();
    await _player?.stop();
  }

  @override
  void dispose() {
    _gone = true;
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }
}

/// m:ss.
String clockLabel(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

/// Play button, seek bar, time and speed for one voice message.
class VoiceMessageBubble extends StatelessWidget {
  const VoiceMessageBubble({super.key, required this.message, required this.player});

  final FriendMessage message;
  final VoicePlayer player;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: player,
        builder: (context, _) {
          final mine = player.currentId == message.id;
          final total = Duration(milliseconds: message.durationMs ?? 0);
          final at = mine ? player.position : Duration.zero;
          final max = total.inMilliseconds.clamp(1, 1 << 31).toDouble();
          return SizedBox(
            width: 230,
            child: Row(children: [
              IconButton(
                tooltip: mine && player.playing ? 'Pause voice message' : 'Play voice message',
                icon: mine && player.loading
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(mine && player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        size: 30, color: AppColors.goldMid),
                onPressed: () async {
                  final ok = await player.toggle(message);
                  if (!ok && context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(const SnackBar(content: Text('That voice message could not be played.')));
                  }
                },
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderThemeData(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: SliderComponentShape.noOverlay,
                    activeTrackColor: AppColors.goldMid,
                    thumbColor: AppColors.goldMid,
                    inactiveTrackColor: AppColors.birch,
                  ),
                  child: Slider(
                    max: max,
                    value: at.inMilliseconds.toDouble().clamp(0, max),
                    semanticFormatterCallback: (v) => clockLabel(Duration(milliseconds: v.round())),
                    onChanged: mine ? (v) => player.seek(Duration(milliseconds: v.round())) : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (mine)
                InkWell(
                  onTap: player.nextSpeed,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('${player.speed == 1.5 ? '1.5' : player.speed.toInt()}×',
                        style: AppFonts.mono(size: 12, weight: FontWeight.w600, color: AppColors.ink2)),
                  ),
                )
              else
                Text(clockLabel(total), style: AppFonts.mono(size: 12, color: AppColors.ink4)),
            ]),
          );
        },
      );
}
