import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// Records one voice message at a time to a temporary file.
class VoiceRecorder {
  final AudioRecorder _recorder = AudioRecorder();
  final Stopwatch _clock = Stopwatch();

  Duration get elapsed => _clock.elapsed;

  /// Loudness from 0 to 1, for the moving bars.
  Stream<double> get level => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 120))
      .map((a) => ((a.current + 45) / 45).clamp(0.0, 1.0));

  /// Asks for the microphone the first time. False when it is not allowed.
  Future<bool> allowed() => _recorder.hasPermission();

  Future<void> start() async {
    final dir = await getTemporaryDirectory();
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 48000, sampleRate: 44100, numChannels: 1),
      path: '${dir.path}/voice_${DateTime.now().microsecondsSinceEpoch}.m4a',
    );
    _clock
      ..reset()
      ..start();
  }

  /// The recording, or null when nothing usable was captured.
  Future<({Uint8List bytes, int durationMs})?> stop() async {
    _clock.stop();
    final path = await _recorder.stop();
    if (path == null) return null;
    final file = File(path);
    try {
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : (bytes: bytes, durationMs: _clock.elapsedMilliseconds);
    } finally {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  Future<void> cancel() async {
    _clock.stop();
    await _recorder.cancel();
  }

  Future<void> dispose() => _recorder.dispose();
}
