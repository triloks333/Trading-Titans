import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../services/churn_telemetry_service.dart';
import '../services/friends_service.dart';

/// Add friend / Requested / Accept / Friends for one person. Looks up the
/// status itself unless [initial] is given. Draws nothing for yourself.
///
/// Put it anywhere a person is shown: `FriendButton(userId: id, name: name)`.
class FriendButton extends StatefulWidget {
  const FriendButton({super.key, required this.userId, required this.name, this.initial, this.onChanged, this.compact = false});

  final String userId;
  final String name;
  final FriendStatus? initial;
  final ValueChanged<FriendStatus>? onChanged;

  /// Small, for list rows. Otherwise full width.
  final bool compact;

  @override
  State<FriendButton> createState() => _FriendButtonState();
}

class _FriendButtonState extends State<FriendButton> {
  late FriendStatus? _status = widget.initial;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (_status == null) _load();
  }

  @override
  void didUpdateWidget(FriendButton old) {
    super.didUpdateWidget(old);
    if (old.userId != widget.userId || old.initial != widget.initial) {
      _status = widget.initial;
      if (_status == null) _load();
    }
  }

  Future<void> _load() async {
    final id = widget.userId;
    try {
      final s = await FriendsService.instance.status(id);
      if (mounted && id == widget.userId) setState(() => _status = s);
    } catch (_) {
      // Offline or signed out: no button is better than a wrong one.
    }
  }

  Future<void> _run(String tap, Future<FriendStatus> Function() action) async {
    ChurnTelemetryService.instance.recordButtonTap(tap);
    setState(() => _busy = true);
    try {
      final s = await action();
      if (!mounted) return;
      setState(() => _status = s);
      widget.onChanged?.call(s);
    } on FriendsException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmRemove({required bool friends}) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(friends ? 'Remove ${widget.name}?' : 'Cancel request?'),
        content: Text(friends
            ? 'You\'ll stop seeing each other\'s messages in Friends chat, old ones included.'
            : '${widget.name} won\'t see your request any more.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: Text(friends ? 'Remove' : 'Cancel request')),
        ],
      ),
    );
    if (yes == true && mounted) {
      await _run('friend_remove', () => FriendsService.instance.remove(widget.userId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = FriendsService.instance;
    final id = widget.userId;
    final (label, icon, primary, VoidCallback action) = switch (_status) {
      null || FriendStatus.self => ('', Icons.person, false, () {}),
      FriendStatus.none => ('Add friend', Icons.person_add_alt_1_rounded, true,
          () => _run('friend_add', () => f.sendRequest(id))),
      FriendStatus.requested => ('Requested', Icons.schedule_rounded, false, () => _confirmRemove(friends: false)),
      FriendStatus.incoming => ('Accept', Icons.check_rounded, true,
          () => _run('friend_accept', () => f.respond(id, accept: true))),
      FriendStatus.friends => ('Friends', Icons.how_to_reg_rounded, false, () => _confirmRemove(friends: true)),
      FriendStatus.blocked => ('Unblock', Icons.block_rounded, false,
          () => _run('friend_unblock', () => f.unblock(id))),
    };
    if (label.isEmpty) return const SizedBox.shrink();

    final size = widget.compact ? const Size(0, 40) : const Size.fromHeight(48);
    final padding = widget.compact ? const EdgeInsets.symmetric(horizontal: 12) : null;
    final child = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 17),
      const SizedBox(width: 6),
      Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
    ]);
    return primary
        ? FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: AppColors.imperialGold, foregroundColor: Colors.white, minimumSize: size, padding: padding),
            onPressed: _busy ? null : action,
            child: child,
          )
        : OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: AppColors.ink2, minimumSize: size, padding: padding),
            onPressed: _busy ? null : action,
            child: child,
          );
  }
}
