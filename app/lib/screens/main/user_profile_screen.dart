import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../models/challenge.dart';
import '../../services/avatar_store.dart';
import '../../services/churn_telemetry_service.dart';
import '../../services/auth_service.dart';
import '../../services/contest_service.dart' show badgeLabel;
import '../../services/friends_service.dart';
import '../../services/supabase_service.dart';
import '../../widgets/auth_kit.dart';
import '../../widgets/chat_image_viewer.dart';
import '../../widgets/error_state.dart';
import '../../widgets/friend_button.dart';
import '../../widgets/plan_badge.dart';
import '../../widgets/profile_photo_sheet.dart';
import '../../widgets/titan_avatar.dart';
import '../../widgets/upgrade_sheet.dart';
import 'edit_profile_screen.dart';

/// Opens the public profile of [userId]. Completes when it is closed.
Future<void> openUserProfile(BuildContext context, String userId) {
  ChurnTelemetryService.instance.recordButtonTap('open_user_profile');
  return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => UserProfileScreen(userId: userId)));
}

/// "62%", or null when nothing has been closed yet.
String? winRateLabel(int won, int closed) => closed <= 0 ? null : '${(100 * won / closed).round()}%';

typedef ProfileLoader = Future<Map<String, dynamic>?> Function(String userId);

/// What other people see about a member: photo, status and trading record.
///
/// Every figure comes from `public_profile()`, which decides what is public.
/// There is no money on it, so nobody's balance or profit is exposed.
class UserProfileScreen extends StatefulWidget {
  const UserProfileScreen({super.key, required this.userId, this.loader, this.isAdminViewer});

  final String userId;

  /// Replaces the `public_profile` call (tests).
  final ProfileLoader? loader;

  /// Replaces the check for whether the viewer is an admin (tests).
  final bool? isAdminViewer;

  @override
  State<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends State<UserProfileScreen> {
  Map<String, dynamic>? _p;
  bool _loading = true;
  bool _busy = false;
  // Known only after a change made from the menu; the button looks itself up otherwise.
  FriendStatus? _friend;
  int _friendVersion = 0;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await (widget.loader ?? SupabaseService().getPublicProfile)(widget.userId);
      if (p != null) AvatarStore.instance.put(widget.userId, p['avatar_path'] as String?);
      if (mounted) setState(() => (_p = p, _error = null, _loading = false));
    } catch (e) {
      if (mounted) setState(() => (_error = e, _loading = false));
    }
  }

  int _n(String key) => (_p?[key] as num?)?.toInt() ?? 0;
  bool get _viewerIsAdmin => widget.isAdminViewer ?? context.read<AuthService>().user?.isAdmin == true;
  bool get _isMe => _p?['is_me'] == true;
  String get _bio => _p?['bio'] as String? ?? '';
  String get _name => _p?['name'] as String? ?? 'Titan';

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  // ── Actions ────────────────────────────────────────────────────────────────

  Future<void> _toggleFollow() async {
    final following = _p?['following'] == true;
    ChurnTelemetryService.instance.recordButtonTap(following ? 'trader_unfollow' : 'trader_follow');
    setState(() => _busy = true);
    try {
      final api = SupabaseService();
      await (following ? api.unfollowTrader(widget.userId) : api.followTrader(widget.userId));
      await _load();
    } catch (e) {
      if (!mounted) return;
      if (await handlePlanLimitError(context, e, source: 'follow_trader')) return;
      if (!mounted) return;
      _say('$e'.contains('20 traders') ? 'You can follow up to 20 traders. Unfollow someone first.' : "Couldn't update. Try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _report() async {
    ChurnTelemetryService.instance.recordButtonTap('profile_report');
    final reason = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text("What's wrong with this profile?", style: AppText.cardTitle),
          const SizedBox(height: AppSpacing.sm),
          for (final (value, label) in const [
            ('photo', "The photo isn't appropriate"),
            ('name', "The name or bio isn't appropriate"),
            ('impersonation', 'Pretending to be someone else'),
            ('other', 'Something else'),
          ])
            ListTile(
              title: Text(label, style: AppFonts.sans(size: 15, color: AppColors.ink)),
              onTap: () => Navigator.pop(sheet, value),
            ),
          const SizedBox(height: AppSpacing.sm),
        ]),
      ),
    );
    if (reason == null) return;
    try {
      await SupabaseService().reportProfile(widget.userId, reason);
      if (mounted) _say('Reported. Thanks, an admin will take a look.');
    } catch (e) {
      if (mounted) _say("That report couldn't be sent. Try again later.");
    }
  }

  Future<void> _block() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Block $_name?'),
        content: const Text("You won't see each other's messages, and they can't send you a friend request."),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.bear),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    ChurnTelemetryService.instance.recordButtonTap('profile_block');
    try {
      final status = await FriendsService.instance.block(widget.userId);
      if (mounted) setState(() => (_friend = status, _friendVersion++));
    } on FriendsException catch (e) {
      if (mounted) _say(e.message);
    }
  }

  Future<void> _adminRemove({required bool block}) async {
    try {
      await SupabaseService().adminRemoveAvatar(widget.userId, block: block);
      AvatarStore.instance.put(widget.userId, null);
      await _load();
      if (mounted) _say(block ? "Photo removed. They can't add another." : 'Photo removed.');
    } catch (e) {
      if (mounted) _say("That photo couldn't be removed.");
    }
  }

  Future<void> _adminClearBio() async {
    try {
      await SupabaseService().adminClearBio(widget.userId);
      await _load();
      if (mounted) _say('Bio removed.');
    } catch (e) {
      if (mounted) _say("That bio couldn't be removed.");
    }
  }

  // ── Layout ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 10, AppSpacing.lg, 10),
            child: Row(children: [
              AuthIconButton(icon: Icons.arrow_back_rounded, label: 'Back', onTap: () => Navigator.of(context).maybePop()),
              const Spacer(),
              if (p != null && !_isMe) _menu(p),
            ]),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? ErrorState(
                        message: "We couldn't load this profile. Please try again.",
                        error: _error,
                        screen: 'user_profile',
                        onRetry: () {
                          setState(() => _loading = true);
                          _load();
                        })
                    : p == null
                        ? Center(child: Text('This member is no longer on Trading Titans.', style: AppText.body))
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.xl),
                              children: [
                                _identity(p),
                                const SizedBox(height: AppSpacing.lg),
                                _actions(p),
                                _record(),
                                const SizedBox(height: AppSpacing.md),
                                _tiles(p),
                                if (_n('trades') > 0) ...[const SizedBox(height: AppSpacing.md), _mix()],
                                if (_badges(p).isNotEmpty) ...[const SizedBox(height: AppSpacing.md), _cup(p)],
                                const SizedBox(height: AppSpacing.lg),
                                Text('Practice trades with virtual money. For learning only, not advice.',
                                    textAlign: TextAlign.center, style: AppFonts.sans(size: 11, color: AppColors.ink4)),
                              ],
                            ),
                          ),
          ),
        ]),
      ),
    );
  }

  Widget _menu(Map<String, dynamic> p) => PopupMenuButton<VoidCallback>(
        tooltip: 'More options',
        icon: Icon(Icons.more_vert_rounded, color: AppColors.ink),
        onSelected: (run) => run(),
        itemBuilder: (_) => [
          if (_friend != FriendStatus.blocked) PopupMenuItem(value: _block, child: const Text('Block')),
          PopupMenuItem(value: _report, child: const Text('Report profile')),
          if (_viewerIsAdmin && p['avatar_path'] != null) ...[
            PopupMenuItem(value: () => _adminRemove(block: false), child: const Text('Remove photo (admin)')),
            PopupMenuItem(value: () => _adminRemove(block: true), child: const Text('Remove photo and block new ones (admin)')),
          ],
          if (_viewerIsAdmin && _bio.isNotEmpty) PopupMenuItem(value: _adminClearBio, child: const Text('Remove bio (admin)')),
        ],
      );

  /// The outline that shows someone's status at a glance.
  Color _ring(Map<String, dynamic> p) => p['is_admin'] == true
      ? AppColors.titanGold
      : switch (p['tier']) {
          'titan' => AppColors.violet,
          'pro' => AppColors.goldMid,
          _ => AppColors.birch,
        };

  Widget _identity(Map<String, dynamic> p) {
    final since = DateTime.tryParse('${p['member_since']}')?.toLocal();
    final level = TitanLevel.forXp(_n('xp'));
    return Column(children: [
      ListenableBuilder(
        listenable: AvatarStore.instance,
        builder: (context, _) {
          final url = AvatarStore.instance.urlFor(widget.userId);
          return Stack(clipBehavior: Clip.none, children: [
            TitanAvatar(
              userId: widget.userId,
              name: _name,
              size: 120,
              ring: _ring(p),
              ringWidth: 3,
              onTap: url != null
                  ? () => ChatImageViewer.show(context, imageUrl: url, authorName: _name)
                  : _isMe
                      ? () => showProfilePhotoSheet(context)
                      : null,
            ),
            if (_isMe)
              Positioned(
                right: -4,
                bottom: -4,
                child: Semantics(
                  button: true,
                  label: 'Change your photo',
                  child: Material(
                    color: AppColors.imperialGold,
                    shape: CircleBorder(side: BorderSide(color: AppColors.parchment, width: 3)),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => showProfilePhotoSheet(context),
                      child: const SizedBox.square(dimension: 44, child: Icon(Icons.photo_camera_rounded, size: 19, color: Colors.white)),
                    ),
                  ),
                ),
              ),
          ]);
        },
      ),
      const SizedBox(height: 14),
      Text(_name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.sans(size: 24, weight: FontWeight.w700, color: AppColors.ink)),
      const SizedBox(height: AppSpacing.sm),
      Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 6, children: [
        if (p['is_admin'] == true) _tag('ADMIN', AppColors.titanGold, AppColors.titanGoldSoft),
        if (p['tier'] == 'pro' || p['tier'] == 'titan')
          PlanBadge(tier: p['tier'] as String)
        else if (p['is_admin'] != true)
          _tag('FREE MEMBER', AppColors.ink3, AppColors.cream),
        _tag('LEVEL ${TitanLevel.ladder.indexOf(level) + 1} · ${level.name.toUpperCase()}', AppColors.ink3, AppColors.cream),
      ]),
      if (_bio.isNotEmpty) ...[
        const SizedBox(height: AppSpacing.md),
        Text(_bio, textAlign: TextAlign.center, style: AppFonts.sans(size: 14, color: AppColors.ink2, height: 1.4)),
      ],
      const SizedBox(height: AppSpacing.sm),
      Text(
        [
          if (since != null) 'Member since ${DateFormat('MMM yyyy').format(since)}',
          if (_n('streak') >= 2) '${_n('streak')}-day streak',
        ].join(' · '),
        textAlign: TextAlign.center,
        style: AppText.bodySmall,
      ),
    ]);
  }

  Widget _tag(String text, Color color, Color fill) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: AppCard.badge(fill),
        child: Text(text, style: AppFonts.sans(size: 10, weight: FontWeight.w700, color: color, spacing: 0.5)),
      );

  Widget _actions(Map<String, dynamic> p) {
    final following = p['following'] == true;
    if (_isMe) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.lg),
        child: Column(children: [
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: () async {
              await openEditProfile(context);
              if (mounted) await _load();
            },
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Edit profile'),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text('This is how other members see you.', textAlign: TextAlign.center, style: AppText.bodySmall),
        ]),
      );
    }
    return Column(children: [
      FriendButton(
        key: ValueKey(_friendVersion),
        userId: widget.userId,
        name: _name,
        initial: _friend,
        onChanged: (s) => setState(() => _friend = s),
      ),
      // Following is separate from friendship: it is the Pro feature that shows trades.
      if (following || p['shares_trades'] == true) ...[
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: _busy ? null : _toggleFollow,
          icon: Icon(following ? Icons.notifications_active_outlined : Icons.notifications_none_rounded, size: 18),
          label: Text(following ? 'Following trades' : 'Follow trades (Pro)'),
        ),
      ],
      const SizedBox(height: AppSpacing.lg),
    ]);
  }

  Widget _card({required Widget child}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: AppColors.pureWhite,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: AppColors.birch),
        ),
        child: child,
      );

  /// Win rate, with the won and lost split it comes from.
  Widget _record() {
    final closed = _n('closed'), won = _n('won');
    final rate = winRateLabel(won, closed);
    final recent = winRateLabel(_n('won_30d'), _n('closed_30d'));
    if (rate == null) {
      return _card(
        child: Text(_isMe ? "You haven't closed a trade yet. Your win rate will show here." : '$_name hasn\'t closed a trade yet.',
            textAlign: TextAlign.center, style: AppText.body),
      );
    }
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Wraps rather than overflows on small phones and with large text.
        SizedBox(
          width: double.infinity,
          child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: AppSpacing.md, children: [
            Text.rich(TextSpan(children: [
              TextSpan(text: rate, style: AppText.valueLarge),
              TextSpan(text: '  win rate', style: AppText.body),
            ])),
            if (recent != null) Text('$recent last 30 days', style: AppText.bodySmall),
          ]),
        ),
        const SizedBox(height: AppSpacing.md),
        _bar([(won, AppColors.bull), (closed - won, AppColors.bear)]),
        const SizedBox(height: AppSpacing.sm),
        Row(children: [
          Text('${_count(won)} won', style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: AppColors.bull)),
          const Spacer(),
          Text('${_count(closed - won)} lost', style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: AppColors.bear)),
        ]),
      ]),
    );
  }

  Widget _tiles(Map<String, dynamic> p) {
    final best = (p['best_trade_pct'] as num?)?.toDouble();
    final tiles = [
      ('Trades', _count(_n('trades')), null),
      ('Trades won', _count(_n('won')), null),
      ('F&O trades', _count(_n('fo_trades')), null),
      ('Best trade', best == null ? '–' : '+${NumberFormat('#,##0.#').format(best)}%', best == null ? null : AppColors.bull),
      ('Challenges done', _count(_n('challenges_done')), null),
      ('Followers', _count(_n('followers')), null),
    ];
    Widget tile((String, String, Color?) t) => Expanded(
          child: MergeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(t.$2, style: AppFonts.mono(size: 20, weight: FontWeight.w600, color: t.$3 ?? AppColors.ink)),
                ),
                const SizedBox(height: 2),
                Text(t.$1, style: AppFonts.sans(size: 12, color: AppColors.ink4)),
              ]),
            ),
          ),
        );
    return Container(
      decoration: BoxDecoration(
        color: AppColors.pureWhite,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.birch),
      ),
      child: Column(children: [
        for (var i = 0; i < tiles.length; i += 3) ...[
          if (i > 0) Divider(color: AppColors.birch),
          IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (var j = i; j < i + 3; j++) ...[if (j > i) VerticalDivider(width: 1, color: AppColors.birch), tile(tiles[j])],
            ]),
          ),
        ],
      ]),
    );
  }

  /// What they trade, by number of trades.
  Widget _mix() {
    final parts = [
      ('Stocks', _n('stock_trades'), AppColors.imperialGold),
      ('Options', _n('options_trades'), AppColors.violet),
      ('Futures', _n('futures_trades'), AppColors.titanGold),
      ('Crypto', _n('crypto_trades'), AppColors.ink4),
    ].where((e) => e.$2 > 0).toList();
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_isMe ? 'What you trade' : 'What they trade', style: AppText.bodyBold),
        const SizedBox(height: AppSpacing.md),
        _bar([for (final e in parts) (e.$2, e.$3)]),
        const SizedBox(height: AppSpacing.md),
        Wrap(spacing: AppSpacing.lg, runSpacing: AppSpacing.sm, children: [
          for (final (label, n, color) in parts)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text('$label ', style: AppFonts.sans(size: 13, color: AppColors.ink3)),
              Text(_count(n), style: AppFonts.mono(size: 13, weight: FontWeight.w600, color: AppColors.ink)),
            ]),
        ]),
      ]),
    );
  }

  List<String> _badges(Map<String, dynamic> p) =>
      [for (final b in p['cup_badges'] as List? ?? const []) badgeLabel(b as String?)].where((b) => b.isNotEmpty).toList();

  Widget _cup(Map<String, dynamic> p) {
    final counts = <String, int>{};
    for (final b in _badges(p)) {
      counts[b] = (counts[b] ?? 0) + 1;
    }
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.emoji_events_rounded, size: 18, color: AppColors.titanGold),
          const SizedBox(width: 6),
          Text('Titans Cup badges', style: AppText.bodyBold),
        ]),
        const SizedBox(height: AppSpacing.md),
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          for (final e in counts.entries)
            _tag(e.value > 1 ? '${e.key} × ${e.value}' : e.key, AppColors.titanGold, AppColors.titanGoldSoft),
        ]),
      ]),
    );
  }

  /// A split bar. Every part that isn't zero stays visible, however small.
  Widget _bar(List<(int, Color)> parts) {
    final shown = parts.where((e) => e.$1 > 0).toList();
    final total = shown.fold(0, (a, e) => a + e.$1);
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: SizedBox(
          height: 8,
          child: Row(children: [
            for (final (i, e) in shown.indexed) ...[
              if (i > 0) const SizedBox(width: 2),
              Expanded(flex: (1000 * e.$1 / total).ceil().clamp(15, 1000), child: ColoredBox(color: e.$2, child: const SizedBox.expand())),
            ],
          ]),
        ),
      ),
    );
  }

  static String _count(int n) => NumberFormat.decimalPattern('en_IN').format(n);
}
