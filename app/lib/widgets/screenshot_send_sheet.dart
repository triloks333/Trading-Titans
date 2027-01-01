import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../screens/main/friend_group_screens.dart' show GroupAvatar;
import '../services/chat_service.dart';
import '../services/churn_telemetry_service.dart';
import '../services/friend_chat_service.dart';
import '../services/friends_service.dart';
import 'chat_rules.dart';
import 'screenshot_share.dart';
import 'titan_avatar.dart';

/// Picks the chats a screenshot goes to: Titans Room, groups and friends.
Future<void> showScreenshotSendSheet(BuildContext context, ScreenPicture picture) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _SendSheet(picture),
    );

class _SendSheet extends StatefulWidget {
  const _SendSheet(this.picture);
  final ScreenPicture picture;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  /// Stands for Titans Room among the chat ids.
  static const _room = 'titans-room';
  static const _roomName = 'Titans Room';

  /// The same number WhatsApp allows for one forward.
  static const _maxChats = 5;

  final _caption = TextEditingController();
  List<FriendChat>? _chats;
  bool _failed = false;
  String _query = '';
  bool _sending = false;

  /// Chosen chats, id to name.
  final Map<String, String> _chosen = {};

  /// Why a chat did not get it.
  final Map<String, String> _errors = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    try {
      final chats = await FriendChatService.instance.chats();
      if (mounted) setState(() => _chats = chats);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _toggle(String id, String name) => setState(() {
        _errors.remove(id);
        if (_chosen.remove(id) == null && _chosen.length < _maxChats) _chosen[id] = name;
      });

  /// Null when it was sent, or the reason it was not.
  Future<String?> _sendTo(String id, String? caption) async {
    final picture = widget.picture;
    if (id == _room) {
      return ChatService.instance.sendImage(bytes: picture.bytes, extension: picture.extension, caption: caption);
    }
    try {
      await FriendChatService.instance.sendImage(id, picture.bytes, extension: picture.extension, caption: caption);
      return null;
    } on FriendsException catch (e) {
      return e.message;
    }
  }

  Future<void> _send() async {
    if (_sending || _chosen.isEmpty) return;
    if (!await ChatRules.agree(context) || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final typed = _caption.text.trim();
    setState(() {
      _sending = true;
      _errors.clear();
    });
    final sent = <String>[];
    final failed = <String, String>{};
    for (final MapEntry(key: id, value: name) in _chosen.entries.toList()) {
      final error = await _sendTo(id, typed.isEmpty ? null : typed);
      error == null ? sent.add(name) : failed[id] = error;
    }
    if (sent.isNotEmpty) {
      ChurnTelemetryService.instance.recordButtonTap('screenshot_share_sent', extra: {'chats': sent.length});
    }
    final done = failed.isEmpty;
    if (mounted) {
      if (done) {
        Navigator.of(context).pop();
      } else {
        // The ones that did not go stay chosen, so Send tries only those again.
        setState(() {
          _sending = false;
          _chosen.removeWhere((id, _) => !failed.containsKey(id));
          _errors.addAll(failed);
        });
      }
    }
    // With the sheet still open, the reasons are next to each chat.
    if (done || !mounted) {
      messenger?.showSnackBar(SnackBar(
          content: Text(done ? 'Sent to ${sentToLabel(sent)}' : 'Not sent everywhere. ${failed.values.first}')));
    }
  }

  void _enlarge() => showDialog<void>(
        context: context,
        builder: (dialog) => GestureDetector(
          onTap: () => Navigator.pop(dialog),
          child: InteractiveViewer(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: Image.memory(widget.picture.bytes, semanticLabel: 'Your screenshot'),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final chats = _chats ?? const <FriendChat>[];
    final q = _query.trim().toLowerCase();
    bool shown(String name) => name.toLowerCase().contains(q);
    final groups = [for (final c in chats) if (c.isGroup && shown(c.name)) c];
    final friends = [for (final c in chats) if (!c.isGroup && shown(c.name)) c];
    return PopScope(
      canPop: !_sending,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  _top(),
                  if (chats.length > 8)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, 0),
                      child: TextField(
                        decoration: const InputDecoration(hintText: 'Search chats', prefixIcon: Icon(Icons.search_rounded)),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    ),
                  const SizedBox(height: AppSpacing.sm),
                  if (shown(_roomName))
                    _row(_room, _roomName, 'Everyone in the app can see it', const _RoomAvatar()),
                  if (groups.isNotEmpty) _heading('Groups'),
                  for (final c in groups) _row(c.id, c.name, '${c.memberCount} people', const GroupAvatar(size: 40)),
                  if (friends.isNotEmpty) _heading('Friends'),
                  for (final c in friends)
                    _row(c.id, c.name, null, TitanAvatar(userId: c.otherUserId, name: c.name, size: 40)),
                  if (_failed)
                    Center(child: TextButton(onPressed: _load, child: const Text('Couldn\'t load your chats. Try again')))
                  else if (_chats == null)
                    const Padding(
                        padding: EdgeInsets.all(AppSpacing.lg), child: Center(child: CircularProgressIndicator())),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _sending || _chosen.isEmpty ? null : _send,
                    child: Text(_sending
                        ? 'Sending…'
                        : _chosen.isEmpty
                            ? 'Choose a chat'
                            : _chosen.length == 1
                                ? 'Send to ${_chosen.values.first}'
                                : 'Send to ${_chosen.length} chats',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _top() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(onTap: _enlarge, child: ScreenPictureThumb(widget.picture, width: 72, height: 128)),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Send screenshot', style: AppText.cardTitle),
              const SizedBox(height: 2),
              Text(
                  widget.picture.isPrivateChat
                      ? 'This shows a private chat. Ask before you share what others wrote.'
                      : 'Tap the picture to check that nothing private is showing.',
                  style: AppText.bodySmall),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: _caption,
                enabled: !_sending,
                minLines: 1,
                maxLines: 3,
                maxLength: 500,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Add a message', counterText: ''),
              ),
            ]),
          ),
        ]),
      );

  Widget _heading(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, 2),
        child: Text(title, style: AppText.sectionLabel),
      );

  Widget _row(String id, String name, String? detail, Widget avatar) {
    final error = _errors[id];
    final chosen = _chosen.containsKey(id);
    return CheckboxListTile(
      key: ValueKey(id),
      value: chosen,
      onChanged: _sending || (!chosen && _chosen.length >= _maxChats) ? null : (_) => _toggle(id, name),
      secondary: avatar,
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold),
      subtitle: error != null
          ? Text(error, style: AppText.bodySmall.copyWith(color: AppColors.bear))
          : detail == null
              ? null
              : Text(detail, style: AppText.bodySmall),
    );
  }
}

/// "Asha", "Asha and Ravi" or "Asha and 2 more".
@visibleForTesting
String sentToLabel(List<String> names) => switch (names) {
      [final a] => a,
      [final a, final b] => '$a and $b',
      [final a, ...final rest] => '$a and ${rest.length} more',
      _ => '',
    };

class _RoomAvatar extends StatelessWidget {
  const _RoomAvatar();

  @override
  Widget build(BuildContext context) => Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(color: AppColors.goldPale, shape: BoxShape.circle),
        child: Icon(Icons.forum_rounded, size: 21, color: AppColors.goldMid),
      );
}
