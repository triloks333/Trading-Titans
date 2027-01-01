import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/friends_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_state.dart';
import '../../widgets/friend_button.dart';
import '../../widgets/plan_badge.dart';
import '../../widgets/titan_avatar.dart';
import 'convert_account_screen.dart';
import 'refer_earn_screen.dart';
import 'user_profile_screen.dart';

/// Find people, answer requests, and manage friends and blocked people.
class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key});

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> {
  final _query = TextEditingController();
  Timer? _debounce;
  FriendLists? _lists;
  Object? _error;

  /// Null when nothing is being searched.
  List<FriendPerson>? _found;
  String? _searchError;
  bool _searching = false;

  late final bool _isGuest = context.read<AuthService>().isGuest;

  @override
  void initState() {
    super.initState();
    if (!_isGuest) _load();
    FriendsService.instance.changes.addListener(_load);
  }

  @override
  void dispose() {
    FriendsService.instance.changes.removeListener(_load);
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final lists = await FriendsService.instance.lists();
      if (mounted) setState(() => (_lists = lists, _error = null));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _onQuery(String q) {
    _debounce?.cancel();
    if (q.trim().length < 2) {
      setState(() => (_found = null, _searching = false, _searchError = null));
      return;
    }
    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final found = await FriendsService.instance.search(q);
        // A slower answer to an older search must not replace this one.
        if (mounted && _query.text == q) setState(() => (_found = found, _searching = false, _searchError = null));
      } on FriendsException catch (e) {
        if (mounted && _query.text == q) setState(() => (_searchError = e.message, _searching = false));
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Friends')),
        body: SafeArea(
          child: _isGuest
              ? EmptyState(
                  icon: Icons.group_outlined,
                  title: 'Add your friends',
                  message: 'Make your account permanent to add friends, compare ranks and chat.',
                  actionLabel: 'Make account permanent',
                  onAction: () => Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => const ConvertAccountScreen())),
                )
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, AppSpacing.sm),
                    child: TextField(
                      controller: _query,
                      onChanged: _onQuery,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        labelText: 'Find people',
                        hintText: 'Name or invite code',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _query.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () {
                                  _query.clear();
                                  _onQuery('');
                                },
                              ),
                      ),
                    ),
                  ),
                  Expanded(child: _query.text.trim().length >= 2 ? _results() : _people()),
                ]),
        ),
      );

  Widget _results() {
    final found = _found;
    if (_searchError != null) return Center(child: Text(_searchError!, style: AppText.body));
    if (found == null || (_searching && found.isEmpty)) return const Center(child: CircularProgressIndicator());
    if (found.isEmpty) {
      return EmptyState(
        icon: Icons.person_search_outlined,
        title: 'Nobody by that name',
        message: 'Check the spelling, or invite them to Trading Titans.',
        actionLabel: 'Invite a friend',
        onAction: _invite,
      );
    }
    return ListView(children: [for (final p in found) _row(p)]);
  }

  void _invite() =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ReferEarnScreen()));

  Widget _people() {
    final lists = _lists;
    if (lists == null) {
      return _error == null
          ? const Center(child: CircularProgressIndicator())
          : ErrorState(message: 'We couldn\'t load your friends. Please try again.', error: _error, screen: 'friends', onRetry: _load);
    }
    final sections = [
      ('Friend requests', lists.incoming),
      ('Your friends', lists.friends),
      ('People you may know', lists.suggested),
      ('Requests you sent', lists.outgoing),
      ('Blocked', lists.blocked),
    ];
    if (sections.every((s) => s.$2.isEmpty)) {
      return EmptyState(
        icon: Icons.group_add_outlined,
        title: 'No friends yet',
        message: 'Search for someone above. Friends share a leaderboard and a private chat.',
        actionLabel: 'Invite a friend',
        onAction: _invite,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
        for (final (title, people) in sections)
          if (people.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, 4),
              child: Text('$title · ${people.length}', style: AppText.sectionLabel),
            ),
            for (final p in people) _row(p),
          ],
        Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: OutlinedButton.icon(
              onPressed: _invite, icon: const Icon(Icons.share_outlined, size: 18), label: const Text('Invite a friend')),
        ),
      ]),
    );
  }

  Widget _row(FriendPerson p) => ListTile(
        key: ValueKey(p.id),
        leading: TitanAvatar(userId: p.id, name: p.name, size: 40),
        title: Row(children: [
          Flexible(child: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold)),
          if (p.isAdmin) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: AppCard.badge(AppColors.imperialGold),
              child: Text('ADMIN', style: AppText.badge.copyWith(fontSize: 8.5, color: Colors.white)),
            ),
          ],
          const SizedBox(width: 6),
          PlanBadge(tier: p.tier, compact: true),
        ]),
        onTap: () => openUserProfile(context, p.id),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          FriendButton(userId: p.id, name: p.name, initial: p.status, compact: true),
          if (p.status == FriendStatus.incoming)
            IconButton(
              tooltip: 'Decline ${p.name}',
              icon: Icon(Icons.close_rounded, color: AppColors.ink4),
              onPressed: () async {
                try {
                  await FriendsService.instance.respond(p.id, accept: false);
                } on FriendsException catch (e) {
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
                }
              },
            ),
        ]),
      );
}
