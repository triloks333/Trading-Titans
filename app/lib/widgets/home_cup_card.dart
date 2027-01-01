import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme.dart';
import '../screens/main/contest_screen.dart';
import '../services/churn_telemetry_service.dart';
import '../services/contest_markets.dart';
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
                if (reason == 'excluded') _previewTag() else if (entry == null && cupIsNewWeek(contest, now: now)) _newWeekTag(),
              ]),
              const SizedBox(height: AppSpacing.sm),
              Text(countdown, key: const Key('home_cup_countdown'), style: AppFonts.mono(size: 14, weight: FontWeight.w600, color: AppColors.ink)),
              const SizedBox(height: 2),
              Text(
                '$entrants player${entrants == 1 ? '' : 's'} · everyone starts with ${cupMoney((contest['starting_cash'] as num?) ?? 0)}',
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

  Widget _newWeekTag() => Container(
        key: const Key('home_cup_new_week'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: AppCard.badge(AppColors.titanGold),
        child: Text('NEW WEEK', style: AppText.badge.copyWith(color: AppColors.pureWhite)),
      );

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


/// True for the first 36 hours of a contest, when Home flags the Cup as a new week.
bool cupIsNewWeek(Map<String, dynamic> contest, {DateTime? now}) {
  final starts = DateTime.tryParse(contest['starts_at']?.toString() ?? '');
  if (starts == null) return false;
  final age = (now ?? DateTime.now()).difference(starts);
  return !age.isNegative && age < const Duration(hours: 36);
}

const _cupPromptShownKey = 'cup_prompt_after_first_trade_shown';

/// After a user's first trade from Home: one sheet that offers the Titans Cup,
/// with Join in one tap. Shown once per install, and only when they can join.
Future<void> maybeShowCupPromptAfterFirstTrade(BuildContext context, {ContestApi? api}) async {
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_cupPromptShownKey) == true) return;
  final contestApi = api ?? ContestService();
  Map<String, dynamic> current;
  try {
    current = await contestApi.current();
  } catch (_) {
    return;
  }
  final contest = current['contest'];
  if (current['can_join'] != true || contest is! Map || contest['id'] == null) return;
  await prefs.setBool(_cupPromptShownKey, true);
  if (!context.mounted) return;
  ChurnTelemetryService.instance.recordButtonTap('cup_prompt_after_first_trade_shown');
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.pureWhite,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
    builder: (_) => CupJoinPrompt(api: contestApi, contest: Map<String, dynamic>.from(contest), entrants: (current['entrants'] as num?)?.toInt() ?? 0),
  );
}

class CupJoinPrompt extends StatefulWidget {
  const CupJoinPrompt({super.key, required this.api, required this.contest, required this.entrants});
  final ContestApi api;
  final Map<String, dynamic> contest;
  final int entrants;

  @override
  State<CupJoinPrompt> createState() => _CupJoinPromptState();
}

class _CupJoinPromptState extends State<CupJoinPrompt> {
  bool _joining = false;
  String? _error;

  Future<void> _join() async {
    ChurnTelemetryService.instance.recordButtonTap('cup_prompt_join_btn');
    setState(() {
      _joining = true;
      _error = null;
    });
    try {
      await widget.api.join(widget.contest['id'] as String);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop();
      messenger?.showSnackBar(const SnackBar(content: Text("You're in the Titans Cup. Your contest cash is ready.")));
    } catch (e) {
      if (mounted) {
        setState(() {
          _joining = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cash = cupMoney((widget.contest['starting_cash'] as num?) ?? 0);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.emoji_events_rounded, color: AppColors.titanGold),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: Text('Nice first trade. Try the Titans Cup next?', style: AppText.cardTitle)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'A free weekly contest. Everyone starts with the same $cash of contest cash, '
            'and your main wallet is not touched.'
            '${widget.entrants > 0 ? ' ${widget.entrants} player${widget.entrants == 1 ? ' is' : 's are'} in this week.' : ''}',
            style: AppText.body,
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(_error!, key: const Key('cup_prompt_error'), style: AppText.bodySmall.copyWith(color: AppColors.bear)),
          ],
          const SizedBox(height: AppSpacing.lg),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('cup_prompt_join'),
              onPressed: _joining ? null : _join,
              child: Text(_joining ? 'Joining…' : 'Join free'),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            width: double.infinity,
            child: TextButton(
              key: const Key('cup_prompt_later'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Not now'),
            ),
          ),
        ]),
      ),
    );
  }
}
