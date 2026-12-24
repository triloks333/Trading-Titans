import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel, Supabase;

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/churn_telemetry_service.dart';
import '../../services/friend_chat_service.dart';
import '../../services/friends_service.dart';
import '../../widgets/chat_rules.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_state.dart';
import '../../widgets/titan_avatar.dart';
import 'convert_account_screen.dart';
import 'friend_chat_screen.dart';
import 'friend_group_screens.dart';
import 'friends_screen.dart';

/// When a chat last moved: "14:05", "Yesterday", "Monday" or "3 Dec".
String chatTimeLabel(DateTime at, [DateTime? now]) {
  final days = DateUtils.dateOnly(now ?? DateTime.now()).difference(DateUtils.dateOnly(at)).inDays;
  if (days <= 0) return DateFormat('HH:mm').format(at);
  if (days == 1) return 'Yesterday';
  return DateFormat(days < 7 ? 'EEEE' : 'd MMM').format(at);
}

/// The Friends tab of Titans Room: my groups on top, then a chat with each friend.
class FriendsChatView extends StatefulWidget {
  const FriendsChatView({super.key});

  @override
  State<FriendsChatView> createState() => _FriendsChatViewState();
}

class _FriendsChatViewState extends State<FriendsChatView> with WidgetsBindingObserver {
  final _chat = FriendChatService.instance;
  List<FriendChat>? _chats;
  FriendChatSummary _summary = const FriendChatSummary();
  Object? _error;
  RealtimeChannel? _channel;
  Timer? _reloadSoon;

  /// Who is typing in each chat.
  final Map<String, DateTime> _typing = {};
  Timer? _typingTick;

  String? get _me => context.read<AuthService>().user?.id;
  late final bool _isGuest = context.read<AuthService>().isGuest;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FriendChatService.isListOpen = true;
    FriendsService.instance.changes.addListener(_load);
    if (!_isGuest) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FriendChatService.isListOpen = false;
    FriendsService.instance.changes.removeListener(_load);
    final channel = _channel;
    if (channel != null) Supabase.instance.client.removeChannel(channel);
    _reloadSoon?.cancel();
    _typingTick?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Realtime misses what arrives while the phone is asleep.
    if (state == AppLifecycleState.resumed && !_isGuest) _load();
  }

  Future<void> _load() async {
    if (_isGuest) return;
    try {
      final chats = await _chat.chats(previews: true);
      final summary = await _chat.summary();
      if (!mounted) return;
      setState(() {
        _chats = chats;
        _summary = summary;
        _error = null;
      });
      _channel ??= _chat.subscribe('list', onMessage: (_, _, _) => _soon(), onState: _onState);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// One reload for a burst of changes.
  void _soon() {
    _reloadSoon?.cancel();
    _reloadSoon = Timer(const Duration(milliseconds: 400), _load);
  }

  void _onState(String chatId, String userId, DateTime? typingAt) {
    if (!mounted) return;
    // Being added to a group arrives here first.
    if (!(_chats ?? const []).any((c) => c.id == chatId)) return _soon();
    if (userId == _me || typingAt == null || DateTime.now().difference(typingAt).abs() > const Duration(seconds: 7)) return;
    setState(() => _typing[chatId] = DateTime.now());
    _typingTick ??= Timer.periodic(const Duration(seconds: 2), (t) {
      final now = DateTime.now();
      setState(() => _typing.removeWhere((_, at) => now.difference(at) > const Duration(seconds: 6)));
      if (_typing.isEmpty) {
        t.cancel();
        _typingTick = null;
      }
    });
  }

  Future<void> _open(FriendChat c) async {
    ChurnTelemetryService.instance.recordButtonTap(c.isGroup ? 'friends_chat_open_group' : 'friends_chat_open_one');
    await openFriendChat(context, c);
    if (mounted) _load();
  }

  Future<void> _newGroup() async {
    ChurnTelemetryService.instance.recordButtonTap('friends_chat_new_group');
    final id = await Navigator.of(context).push(MaterialPageRoute<String>(builder: (_) => const PickFriendsScreen()));
    if (!mounted) return;
    await _load();
    final made = _chats?.where((c) => c.id == id).firstOrNull;
    if (made != null && mounted) await _open(made);
  }

  Future<void> _openFriends() async {
    ChurnTelemetryService.instance.recordButtonTap('friends_chat_open_friends');
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const FriendsScreen()));
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_isGuest) {
      return EmptyState(
        icon: Icons.group_outlined,
        title: 'Chat with your friends',
        message: 'Make your account permanent to add friends and message them here.',
        actionLabel: 'Make account permanent',
        onAction: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const ConvertAccountScreen())),
      );
    }
    final chats = _chats;
    if (chats == null) {
      return _error == null
          ? const Center(child: CircularProgressIndicator())
          : ErrorState(
              message: 'We couldn\'t load your chats. Please try again.', error: _error, screen: 'friends_chat', onRetry: _load);
    }
    final groups = [for (final c in chats) if (c.isGroup) c];
    final friends = [for (final c in chats) if (!c.isGroup) c];
    return Column(children: [
      _bar(canGroup: friends.isNotEmpty),
      Expanded(
        child: chats.isEmpty
            ? EmptyState(
                icon: Icons.group_outlined,
                title: 'Add friends to start chatting',
                message: 'Each friend gets a private chat here, and you can make groups.',
                actionLabel: 'Add friends',
                onAction: _openFriends,
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(bottom: AppSpacing.xl),
                  children: [
                    if (groups.isNotEmpty) ...[
                      _heading(Icons.push_pin_rounded, 'Groups'),
                      for (final c in groups) _row(c),
                    ],
                    if (friends.isNotEmpty) ...[
                      _heading(null, 'Friends'),
                      for (final c in friends) _row(c),
                    ],
                  ],
                ),
              ),
      ),
    ]);
  }

  Widget _bar({required bool canGroup}) => Container(
        decoration: BoxDecoration(color: AppColors.pureWhite, border: Border(bottom: BorderSide(color: AppColors.birch))),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        child: Row(children: [
          if (canGroup)
            TextButton.icon(
                onPressed: _newGroup, icon: const Icon(Icons.group_add_outlined, size: 20), label: const Text('New group')),
          TextButton.icon(
            onPressed: _openFriends,
            icon: Badge(
              isLabelVisible: _summary.requests > 0,
              label: Text('${_summary.requests}'),
              child: const Icon(Icons.person_add_alt_outlined, size: 20),
            ),
            label: const Text('Friends'),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Chat rules',
            icon: Icon(Icons.shield_outlined, size: 20, color: AppColors.ink3),
            onPressed: () => ChatRules.show(context),
          ),
        ]),
      );

  Widget _heading(IconData? icon, String title) => Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, 2),
        child: Row(children: [
          if (icon != null) ...[Icon(icon, size: 13, color: AppColors.goldMid), const SizedBox(width: 5)],
          Text(title, style: AppText.sectionLabel),
        ]),
      );

  Widget _row(FriendChat c) {
    final typing = _typing.containsKey(c.id);
    final fresh = c.unread > 0;
    return ListTile(
      key: ValueKey(c.id),
      leading: c.isGroup ? const GroupAvatar(size: 46) : TitanAvatar(userId: c.otherUserId, name: c.name, size: 46),
      title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold.copyWith(fontSize: 15.5)),
      subtitle: Text(
        typing ? 'typing…' : c.preview(_me),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppFonts.sans(
            size: 13,
            weight: fresh ? FontWeight.w600 : FontWeight.w400,
            color: typing ? AppColors.bull : fresh ? AppColors.ink2 : AppColors.ink3),
      ),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (c.lastAt != null)
          Text(chatTimeLabel(c.lastAt!),
              style: AppFonts.sans(size: 11, color: fresh ? AppColors.goldMid : AppColors.ink4)),
        const SizedBox(height: 4),
        Row(mainAxisSize: MainAxisSize.min, children: [
          if (c.isMuted) Icon(Icons.notifications_off_outlined, size: 15, color: AppColors.ink4, semanticLabel: 'Muted'),
          if (c.tagged) ...[
            const SizedBox(width: 4),
            Icon(Icons.alternate_email_rounded, size: 16, color: AppColors.goldMid, semanticLabel: 'You were tagged'),
          ],
          if (fresh) ...[
            const SizedBox(width: 4),
            Badge(
              backgroundColor: AppColors.imperialGold,
              textColor: Colors.white,
              label: Text(c.unread > 99 ? '99+' : '${c.unread}', semanticsLabel: '${c.unread} unread'),
            ),
          ],
        ]),
      ]),
      onTap: () => _open(c),
    );
  }
}
