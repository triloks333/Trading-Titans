import 'package:flutter/material.dart';

import '../../core/notification_sound_library.dart';
import '../../core/theme.dart';
import '../../services/notification_service.dart';
import '../../services/notification_sounds.dart';
import '../../widgets/auth_kit.dart';

IconData _iconFor(NotificationCategory c) => switch (c) {
      NotificationCategory.orderExecuted => Icons.check_circle_outline_rounded,
      NotificationCategory.orderPending => Icons.schedule_rounded,
      NotificationCategory.orderFailed => Icons.cancel_outlined,
      NotificationCategory.priceAlert => Icons.show_chart_rounded,
      NotificationCategory.riskAlert => Icons.warning_amber_rounded,
      NotificationCategory.chat => Icons.chat_bubble_outline_rounded,
      NotificationCategory.friendsChat => Icons.group_outlined,
      NotificationCategory.league => Icons.emoji_events_outlined,
      NotificationCategory.reward => Icons.card_giftcard_rounded,
      NotificationCategory.news => Icons.article_outlined,
      _ => Icons.notifications_none_rounded,
    };

Widget _page(BuildContext context, String title, {required Widget body, Widget? bottom}) => Scaffold(
      body: SafeArea(
        child: Column(children: [
          Container(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 10, AppSpacing.lg, 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.birch))),
            child: Row(children: [
              AuthIconButton(icon: Icons.arrow_back_rounded, label: 'Back', onTap: () => Navigator.of(context).maybePop()),
              const SizedBox(width: 10),
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.sans(size: 20, weight: FontWeight.w700, color: AppColors.ink)),
              ),
            ]),
          ),
          Expanded(child: body),
          if (bottom != null)
            Container(
              padding: const EdgeInsets.all(AppSpacing.lg),
              decoration: BoxDecoration(
                  color: AppColors.parchment, border: Border(top: BorderSide(color: AppColors.birch))),
              child: bottom,
            ),
        ]),
      ),
    );

Widget _caption(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 22, AppSpacing.lg, 8),
    child: Text(text.toUpperCase(), style: AppText.sectionLabel));

Widget _group(List<Widget> rows) => Container(
      margin: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.pureWhite,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.birch),
      ),
      child: Column(children: [
        for (final (i, row) in rows.indexed) ...[if (i > 0) Divider(color: AppColors.birch), row],
      ]),
    );

Widget _row({
  required IconData icon,
  required String title,
  String? sub,
  Color? iconColor,
  Widget? trailing,
  bool? selected,
  VoidCallback? onTap,
}) =>
    Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(children: [
              Icon(icon, size: 20, color: iconColor ?? AppColors.ink3),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: AppFonts.sans(size: 14, weight: FontWeight.w500, color: AppColors.ink)),
                  if (sub != null) Text(sub, style: AppFonts.sans(size: 12, color: AppColors.ink4)),
                ]),
              ),
              if (trailing != null) ...[const SizedBox(width: 8), trailing],
            ]),
          ),
        ),
      ),
    );

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// The page's one action, with why it failed above it (a snack bar would cover it).
Widget _action(String label, {required bool busy, String? problem, VoidCallback? onPressed}) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem != null) ...[AuthError(problem), const SizedBox(height: AppSpacing.md)],
        AuthPrimaryButton(label: label, busy: busy, onPressed: onPressed),
      ],
    );

const _couldNotSave = "Couldn't change the sound. Check your connection and try again.";

/// Every kind of alert and the sound it makes on this phone.
class NotificationSoundsScreen extends StatefulWidget {
  const NotificationSoundsScreen({super.key});

  @override
  State<NotificationSoundsScreen> createState() => _NotificationSoundsScreenState();
}

class _NotificationSoundsScreenState extends State<NotificationSoundsScreen> with WidgetsBindingObserver {
  List<AlertSound>? _alerts;
  bool _allowed = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from phone settings, where any of this may have changed.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    try {
      final alerts = await NotificationService.instance.alertSounds();
      final allowed = await NotificationService.instance.alertsAllowed();
      if (!mounted) return;
      setState(() {
        _alerts = alerts;
        _allowed = allowed;
        _failed = false;
      });
    } catch (e) {
      debugPrint('Could not load alert sounds: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _open(AlertSound alert) async {
    final changed = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => SoundPickerScreen(alert: alert)));
    await _load();
    if (changed == true && mounted) _say(context, '${alert.name} sound changed');
  }

  @override
  Widget build(BuildContext context) {
    final alerts = _alerts;
    return _page(
      context,
      'Notification sounds',
      body: alerts == null
          ? Center(
              child: _failed
                  ? TextButton(onPressed: _load, child: const Text("Couldn't load your sounds. Try again"))
                  : const CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.only(bottom: 24), children: [
              if (!_allowed) ...[
                const SizedBox(height: AppSpacing.lg),
                _group([
                  _row(
                    icon: Icons.notifications_off_outlined,
                    iconColor: AppColors.bear,
                    title: 'Notifications are off for Trading Titans',
                    sub: 'Turn them on in phone settings to hear these',
                    trailing: Icon(Icons.open_in_new_rounded, size: 18, color: AppColors.ink4),
                    onTap: NotificationSounds.instance.openPhoneSettings,
                  ),
                ]),
              ],
              _caption('Sound for each alert'),
              _group([
                for (final a in alerts)
                  _row(
                    icon: _iconFor(a.category),
                    title: a.name,
                    sub: switch (a.override) {
                      PhoneOverride.off => 'Turned off in phone settings',
                      PhoneOverride.silenced => 'Silenced in phone settings',
                      PhoneOverride.changed => 'Set in phone settings',
                      null => a.choice.title,
                    },
                    trailing: Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.ink4),
                    onTap: () => _open(a),
                  ),
              ]),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 12, AppSpacing.lg, 0),
                child: Text('Sounds change on this phone only.', style: AppText.bodySmall),
              ),
              const SizedBox(height: AppSpacing.lg),
              _group([
                _row(
                  icon: Icons.settings_outlined,
                  title: 'Phone notification settings',
                  sub: 'Pop-ups, vibration and turning alerts off',
                  trailing: Icon(Icons.open_in_new_rounded, size: 18, color: AppColors.ink4),
                  onTap: NotificationSounds.instance.openPhoneSettings,
                ),
              ]),
            ]),
    );
  }
}

/// Tap a sound to hear it, then use it. Pops true once the sound is changed.
class SoundPickerScreen extends StatefulWidget {
  const SoundPickerScreen({super.key, required this.alert});
  final AlertSound alert;

  @override
  State<SoundPickerScreen> createState() => _SoundPickerScreenState();
}

class _SoundPickerScreenState extends State<SoundPickerScreen> {
  final _sounds = NotificationSounds.instance;
  late SoundChoice _selected = widget.alert.choice;
  bool _saving = false;
  String? _problem;
  bool _picking = false;

  @override
  void dispose() {
    _sounds.stop();
    super.dispose();
  }

  void _tap(SoundChoice choice) {
    final wasPlaying = _isPlaying(choice, _sounds.playing.value);
    setState(() {
      _selected = choice;
      _problem = null;
    });
    wasPlaying ? _sounds.stop() : _sounds.playChoice(choice);
  }

  bool _isPlaying(SoundChoice choice, Object? playing) =>
      playing != null && playing == (choice.value ?? choice.source);

  Future<void> _use() async {
    setState(() {
      _saving = true;
      _problem = null;
    });
    await _sounds.stop();
    final ok = await NotificationService.instance.setSound(widget.alert.category, _selected);
    if (!mounted) return;
    if (ok) return Navigator.of(context).pop(true);
    setState(() {
      _saving = false;
      _problem = _couldNotSave;
    });
  }

  Future<void> _fromPhone({required bool tones}) async {
    if (_picking) return;
    _picking = true;
    await _sounds.stop();
    try {
      final audio = await _sounds.pick(tones: tones);
      if (audio == null || !mounted) return;
      final changed = await Navigator.of(context).push<bool>(
          MaterialPageRoute(builder: (_) => SoundTrimScreen(category: widget.alert.category, audio: audio)));
      if (changed == true && mounted) Navigator.of(context).pop(true);
    } catch (e) {
      debugPrint('Could not open the picked audio: $e');
      if (mounted) setState(() => _problem = "Couldn't open that sound. Try another file.");
    } finally {
      _picking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.alert.choice;
    final original = NotificationService.originalSoundFor(widget.alert.category);
    // Someone who changed the sound in phone settings can take it back here.
    final canUse = !_selected.sameSound(current) || widget.alert.override == PhoneOverride.changed;
    return _page(
      context,
      widget.alert.name,
      bottom: _action('Use this sound', busy: _saving, problem: _problem, onPressed: canUse ? _use : null),
      body: ValueListenableBuilder(
        valueListenable: _sounds.playing,
        builder: (context, playing, _) {
          Widget sound(SoundChoice c, {String? sub, IconData? icon}) {
            final on = _selected.sameSound(c);
            return _row(
              icon: _isPlaying(c, playing) ? Icons.stop_circle_outlined : icon ?? Icons.play_circle_outline_rounded,
              iconColor: on ? AppColors.imperialGold : null,
              title: c.title,
              sub: sub,
              selected: on,
              trailing: Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                  size: 20, color: on ? AppColors.imperialGold : AppColors.ink5),
              onTap: _saving ? null : () => _tap(c),
            );
          }

          final chevron = Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.ink4);
          // Not lazy: there are about 50 plain rows.
          return SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 14, AppSpacing.lg, 0),
                child: Text(widget.alert.description, style: AppText.body),
              ),
              _caption('From your phone'),
              _group([
                _row(
                    icon: Icons.library_music_outlined,
                    title: 'Choose a song or audio file',
                    sub: 'Pick any 10 seconds of it',
                    trailing: chevron,
                    onTap: _saving ? null : () => _fromPhone(tones: false)),
                _row(
                    icon: Icons.music_note_outlined,
                    title: "Your phone's ringtones and tones",
                    trailing: chevron,
                    onTap: _saving ? null : () => _fromPhone(tones: true)),
                if (current.source == SoundSource.phone) sound(current, sub: 'From your phone'),
              ]),
              _caption('Standard'),
              _group([
                sound(original, sub: "This alert's own sound"),
                sound(SoundChoice.phoneDefault, sub: 'Same as your other apps'),
                sound(SoundChoice.silent, sub: 'The alert still shows', icon: Icons.volume_off_outlined),
              ]),
              for (final (group, sounds) in kNotificationSoundLibrary) ...[
                _caption(group),
                _group([
                  for (final s in sounds)
                    if (s.file != original.value) sound(SoundChoice(SoundSource.library, s.title, s.file)),
                ]),
              ],
            ]),
          );
        },
      ),
    );
  }
}

/// Chooses which part of a song to use, at most 10 seconds.
class SoundTrimScreen extends StatefulWidget {
  const SoundTrimScreen({super.key, required this.category, required this.audio});
  final NotificationCategory category;
  final PhoneAudio audio;

  @override
  State<SoundTrimScreen> createState() => _SoundTrimScreenState();
}

class _SoundTrimScreenState extends State<SoundTrimScreen> {
  static const _minMs = 1000;
  final _sounds = NotificationSounds.instance;

  /// Some files do not say how long they are; treat those as one short clip.
  late final int _totalMs = widget.audio.length.inMilliseconds > 0
      ? widget.audio.length.inMilliseconds
      : NotificationSounds.maxLength.inMilliseconds;
  late final int _longestMs = _totalMs.clamp(1, NotificationSounds.maxLength.inMilliseconds);
  late int _lengthMs = _longestMs;
  int _startMs = 0;
  bool _saving = false;
  String? _problem;

  int get _lastStartMs => _totalMs - _lengthMs;

  @override
  void dispose() {
    _sounds.stop();
    super.dispose();
  }

  void _play() => _sounds.playPart(
      widget.audio, Duration(milliseconds: _startMs), Duration(milliseconds: _lengthMs));

  void _setStart(int ms) => setState(() => _startMs = ms.clamp(0, _lastStartMs));

  void _nudge(int ms) {
    _setStart(_startMs + ms);
    _play();
  }

  Future<void> _use() async {
    setState(() {
      _saving = true;
      _problem = null;
    });
    await _sounds.stop();
    String? problem;
    try {
      final clip = await _sounds.saveClip(
          widget.audio, Duration(milliseconds: _startMs), Duration(milliseconds: _lengthMs));
      if (!await NotificationService.instance.setSound(widget.category, clip)) problem = _couldNotSave;
    } catch (e) {
      debugPrint('Could not cut the sound: $e');
      problem = "Couldn't use that part. Try another part or another file.";
    }
    if (!mounted) return;
    if (problem == null) return Navigator.of(context).pop(true);
    setState(() {
      _saving = false;
      _problem = problem;
    });
  }

  static String _clock(int ms) {
    final s = ms ~/ 1000;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final canMove = _lastStartMs > 0;
    final seconds = (_lengthMs / 1000).toStringAsFixed(_lengthMs % 1000 == 0 ? 0 : 1);
    return _page(
      context,
      'Choose the part',
      bottom: _action('Use this part', busy: _saving, problem: _problem, onPressed: _use),
      body: ListView(padding: const EdgeInsets.all(AppSpacing.lg), children: [
        Text(widget.audio.title, style: AppText.cardTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        Text('A notification can play up to 10 seconds.', style: AppText.body),
        const SizedBox(height: AppSpacing.lg),
        Container(
          padding: const EdgeInsets.all(AppSpacing.lg),
          decoration: AppCard.primary,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(child: Text('${_clock(_startMs)} to ${_clock(_startMs + _lengthMs)}', style: AppText.valueMed)),
            const SizedBox(height: AppSpacing.md),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(
                  tooltip: 'Start 1 second earlier',
                  onPressed: canMove && !_saving ? () => _nudge(-1000) : null,
                  icon: const Icon(Icons.fast_rewind_rounded)),
              const SizedBox(width: AppSpacing.md),
              ValueListenableBuilder(
                valueListenable: _sounds.playing,
                builder: (_, playing, _) {
                  final on = playing == widget.audio.uri;
                  return IconButton.filled(
                    tooltip: on ? 'Stop' : 'Play this part',
                    iconSize: 32,
                    onPressed: _saving ? null : (on ? _sounds.stop : _play),
                    icon: Icon(on ? Icons.stop_rounded : Icons.play_arrow_rounded),
                  );
                },
              ),
              const SizedBox(width: AppSpacing.md),
              IconButton(
                  tooltip: 'Start 1 second later',
                  onPressed: canMove && !_saving ? () => _nudge(1000) : null,
                  icon: const Icon(Icons.fast_forward_rounded)),
            ]),
            if (canMove) ...[
              const SizedBox(height: AppSpacing.md),
              Text('Start at', style: AppText.bodySmall),
              Slider(
                max: _lastStartMs.toDouble(),
                value: _startMs.toDouble(),
                semanticFormatterCallback: (v) => _clock(v.round()),
                onChanged: _saving ? null : (v) => _setStart(v.round()),
                onChangeEnd: (_) => _play(),
              ),
            ],
            if (_longestMs > _minMs) ...[
              const SizedBox(height: AppSpacing.sm),
              Text('Length: $seconds seconds', style: AppText.bodySmall),
              Slider(
                min: _minMs.toDouble(),
                max: _longestMs.toDouble(),
                value: _lengthMs.toDouble(),
                semanticFormatterCallback: (v) => '${(v / 1000).round()} seconds',
                onChanged: _saving
                    ? null
                    : (v) => setState(() {
                          // Whole seconds, except the very end of a short file.
                          _lengthMs = v >= _longestMs ? _longestMs : (v / 1000).round() * 1000;
                          _lengthMs = _lengthMs.clamp(_minMs, _longestMs);
                          _startMs = _startMs.clamp(0, _lastStartMs);
                        }),
                onChangeEnd: (_) => _play(),
              ),
            ],
          ]),
        ),
      ]),
    );
  }
}
