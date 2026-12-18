import 'dart:async';

import 'package:flutter/material.dart';

import '../core/money.dart';
import '../core/theme.dart';
import '../screens/main/contest_screen.dart';
import '../services/churn_telemetry_service.dart';
import '../services/contest_service.dart';

/// Titans Cup on Home: this week's contest with a live countdown, and Join in
/// one tap right on the card. Loads after Home's first paint and hides itself
/// when there is no contest or the contest backend can't be reached, so Home
/// never waits on it or breaks because of it.
class HomeCupCard extends StatefulWidget {
  const HomeCupCard({super.key, this.api, this.now});

  /// Replaces [ContestService] (tests).
  final ContestApi? api;

  /// Replaces the clock (tests).
  final DateTime Function()? now;

  @override
  State<HomeCupCard> createState() => _HomeCupCardState();
}

class _HomeCupCardState extends State<HomeCupCard> {
  late final ContestApi _api = widget.api ?? ContestService();
  Map<String, dynamic>? _current;
  bool _joining = false;
  Timer? _tick;

  Map<String, dynamic>? get _contest {
    final c = _current?['contest'];
    return c is Map && c['id'] != null ? Map<String, dynamic>.from(c) : null;
  }

  Map<String, dynamic>? get _entry {
    final e = _current?['entry'];
    return e is Map ? Map<String, dynamic>.from(e) : null;
  }

  @override
  void initState() {
    super.initState();
    _load();
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final current = await _api.current();
      if (mounted) setState(() => _current = current);
    } catch (_) {
      // No card rather than an error on Home; the Cup screen shows the details.
      if (mounted) setState(() => _current = null);
    }
  }

  Future<void> _join() async {
    final contest = _contest;
    if (contest == null || _joining) return;
    ChurnTelemetryService.instance.recordButtonTap('home_cup_join_btn');
    setState(() => _joining = true);
    try {
      await _api.join(contest['id'] as String);
      await _load();
      _snack("You're in. Your contest cash is ready.");
    } catch (e) {
      _snack(e.toString());
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  Future<void> _open() async {
    ChurnTelemetryService.instance.recordButtonTap('home_cup_card_open');
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ContestScreen(api: _api)));
    if (mounted) await _load();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final contest = _contest;
    if (contest == null) return const SizedBox.shrink();
    final entry = _entry;
    final now = widget.now?.call() ?? DateTime.now();
    final countdown = cupCountdownLine(contest, joined: entry != null, now: now);
    final entrants = (_current?['entrants'] as num?)?.toInt() ?? 0;
    final canJoin = _current?['can_join'] == true;
    final reason = _current?['join_blocked_reason'] as String?;

    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, 0),
      child: Material(
        color: AppColors.titanGoldSoft,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          key: const Key('home_cup_card'),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: _open,
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: AppColors.titanGold),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.emoji_events_rounded, color: AppColors.titanGold),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text(contest['title']?.toString() ?? 'Titans Cup', style: AppText.cardTitle)),
                if (reason == 'excluded') _previewTag(),
              ]),
              const SizedBox(height: AppSpacing.sm),
              Text(countdown, key: const Key('home_cup_countdown'), style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: AppColors.ink)),
              const SizedBox(height: 2),
              Text(
                '$entrants player${entrants == 1 ? '' : 's'} · everyone starts with ${Money.wallet((contest['starting_cash'] as num?) ?? 0)}',
                style: AppText.bodySmall,
              ),
              const SizedBox(height: AppSpacing.md),
              if (entry != null)
                _joinedRow(contest, entry)
              else if (canJoin)
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('home_cup_join'),
                    onPressed: _joining ? null : _join,
                    child: Text(_joining ? 'Joining…' : 'Join free'),
                  ),
                )
              else
                Text(joinBlockedText(reason), key: const Key('home_cup_blocked'), style: AppText.body),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _previewTag() => Container(
        key: const Key('home_cup_preview'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: AppCard.badge(AppColors.pureWhite),
        child: Text('PREVIEW', style: AppText.badge.copyWith(color: AppColors.ink3)),
      );

  Widget _joinedRow(Map<String, dynamic> contest, Map<String, dynamic> entry) {
    final ret = (entry['return_pct'] as num?)?.toDouble() ?? 0;
    return Row(children: [
      Expanded(
        child: Text(
          contestStandingText(entry, minTrades: (contest['min_trades'] as num?)?.toInt() ?? 3),
          key: const Key('home_cup_standing'),
          style: AppText.bodyBold,
        ),
      ),
      Text(contestPct(ret), style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: ret >= 0 ? AppColors.bull : AppColors.bear)),
      Icon(Icons.chevron_right_rounded, color: AppColors.ink4),
    ]);
  }
}
