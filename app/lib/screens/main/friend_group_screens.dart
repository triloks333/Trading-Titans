import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/friend_chat_service.dart';
import '../../services/friends_service.dart';
import '../../widgets/chat_rules.dart';
import '../../widgets/error_state.dart';
import '../../widgets/titan_avatar.dart';
import 'user_profile_screen.dart';

/// The round picture of a group.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, this.size = 46});
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: AppColors.goldPale, shape: BoxShape.circle),
          child: Icon(Icons.groups_rounded, size: size * 0.58, color: AppColors.goldMid),
        ),
      );
}

/// Picks friends for a new group, or for [addTo]. Closes with the group's id.
class PickFriendsScreen extends StatefulWidget {
  const PickFriendsScreen({super.key, this.addTo, this.already = const {}});

  /// The group to add to. Null makes a new one, which also needs a name.
  final String? addTo;

  /// People already in it.
  final Set<String> already;

  @override
  State<PickFriendsScreen> createState() => _PickFriendsScreenState();
}

class _PickFriendsScreenState extends State<PickFriendsScreen> {
  final _name = TextEditingController();
  final Set<String> _picked = {};
  List<FriendPerson>? _friends;
  Object? _error;
  bool _saving = false;

  bool get _isNew => widget.addTo == null;
  bool get _ready => _picked.isNotEmpty && (!_isNew || _name.text.trim().isNotEmpty) && !_saving;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final lists = await FriendsService.instance.lists();
      if (mounted) {
        setState(() {
          _error = null;
          _friends = [for (final f in lists.friends) if (!widget.already.contains(f.id)) f];
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _save() async {
    if (!await ChatRules.agree(context) || !mounted) return;
    setState(() => _saving = true);
    try {
      final chat = FriendChatService.instance;
      final id = widget.addTo ?? await chat.createGroup(_name.text, _picked.toList());
      if (!_isNew) await chat.addToGroup(id, _picked.toList());
      if (mounted) Navigator.of(context).pop(id);
    } on FriendsException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final friends = _friends;
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'New group' : 'Add people')),
      body: SafeArea(
        child: friends == null
            ? _error == null
                ? const Center(child: CircularProgressIndicator())
                : ErrorState(
                    message: 'We couldn\'t load your friends. Please try again.', error: _error, screen: 'pick_friends', onRetry: _load)
            : Column(children: [
                if (_isNew)
                  Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: TextField(
                      controller: _name,
                      maxLength: 40,
                      textCapitalization: TextCapitalization.words,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Group name', hintText: 'Nifty Gang'),
                    ),
                  ),
                Expanded(
                  child: friends.isEmpty
                      ? Center(child: Text('All your friends are already here.', style: AppText.body))
                      : ListView(children: [
                          for (final f in friends)
                            CheckboxListTile(
                              key: ValueKey(f.id),
                              value: _picked.contains(f.id),
                              secondary: TitanAvatar(userId: f.id, name: f.name, size: 40),
                              title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold),
                              onChanged: (on) => setState(() => on == true ? _picked.add(f.id) : _picked.remove(f.id)),
                            ),
                        ]),
                ),
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _ready ? _save : null,
                      child: Text(_saving
                          ? 'Saving…'
                          : _isNew
                              ? 'Create group${_picked.isEmpty ? '' : ' with ${_picked.length}'}'
                              : 'Add ${_picked.isEmpty ? 'people' : _picked.length}'),
                    ),
                  ),
                ),
              ]),
      ),
    );
  }
}

/// Who is in a group. Its admins can rename it and add or remove people. Closes
/// with true after leaving.
class FriendGroupScreen extends StatefulWidget {
  const FriendGroupScreen({super.key, required this.chat});
  final FriendChat chat;

  @override
  State<FriendGroupScreen> createState() => _FriendGroupScreenState();
}

class _FriendGroupScreenState extends State<FriendGroupScreen> {
  final _service = FriendChatService.instance;
  late String _name = widget.chat.name;
  List<ChatPerson>? _people;
  Object? _error;

  String? get _me => context.read<AuthService>().user?.id;
  bool get _amAdmin => _people?.any((p) => p.id == _me && p.isGroupAdmin) ?? false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final (chat, people) = await (_service.chat(widget.chat.id), _service.people(widget.chat.id)).wait;
      if (mounted) setState(() => (_people = people, _name = chat?.name ?? _name, _error = null));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<bool> _do(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on FriendsException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      return false;
    }
  }

  Future<bool> _confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(dialog, true), child: Text(yes, style: TextStyle(color: AppColors.bear))),
          ],
        ),
      ) ==
      true;

  Future<void> _rename() async {
    final text = TextEditingController(text: _name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Group name'),
        content: TextField(controller: text, maxLength: 40, autofocus: true, textCapitalization: TextCapitalization.words),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialog, text.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == _name) return;
    if (await _do(() => _service.renameGroup(widget.chat.id, name))) await _load();
  }

  Future<void> _add() async {
    await Navigator.of(context).push(MaterialPageRoute<String>(
        builder: (_) => PickFriendsScreen(addTo: widget.chat.id, already: {for (final p in _people ?? const []) p.id})));
    if (mounted) await _load();
  }

  Future<void> _leave() async {
    if (!await _confirm('Leave $_name?', 'You won\'t see this group or its messages any more.', 'Leave')) return;
    if (await _do(() => _service.leaveGroup(widget.chat.id)) && mounted) Navigator.of(context).pop(true);
  }

  Future<void> _onPerson(ChatPerson p) async {
    if (!_amAdmin || p.id == _me) return openUserProfile(context, p.id);
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (id, icon, label) in [
            ('profile', Icons.person_outline_rounded, 'See ${p.name}\'s profile'),
            if (!p.isGroupAdmin) ('admin', Icons.admin_panel_settings_outlined, 'Make group admin'),
            ('remove', Icons.person_remove_outlined, 'Remove from group'),
          ])
            ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(sheet, id)),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    if (pick == 'profile') return openUserProfile(context, p.id);
    if (pick == 'remove' &&
        !await _confirm('Remove ${p.name}?', 'They won\'t see this group any more.', 'Remove')) {
      return;
    }
    final done = await _do(() => pick == 'admin'
        ? _service.makeGroupAdmin(widget.chat.id, p.id)
        : _service.removeFromGroup(widget.chat.id, p.id));
    if (done) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final people = _people;
    return Scaffold(
      appBar: AppBar(title: const Text('Group')),
      body: people == null
          ? _error == null
              ? const Center(child: CircularProgressIndicator())
              : ErrorState(message: 'We couldn\'t load this group. Please try again.', error: _error, screen: 'friend_group', onRetry: _load)
          : SafeArea(
              child: ListView(children: [
                const SizedBox(height: AppSpacing.md),
                const Center(child: GroupAvatar(size: 84)),
                const SizedBox(height: AppSpacing.sm),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (_amAdmin) const SizedBox(width: 48),
                  Flexible(
                    child: Text(_name,
                        textAlign: TextAlign.center,
                        style: AppFonts.sans(size: 20, weight: FontWeight.w700, color: AppColors.ink)),
                  ),
                  if (_amAdmin)
                    IconButton(tooltip: 'Change name', icon: const Icon(Icons.edit_outlined, size: 18), onPressed: _rename),
                ]),
                Center(child: Text('${people.length} people', style: AppText.bodySmall)),
                const SizedBox(height: AppSpacing.md),
                if (_amAdmin)
                  ListTile(
                    leading: Icon(Icons.person_add_alt_1_outlined, color: AppColors.goldMid),
                    title: Text('Add people', style: AppText.bodyBold),
                    onTap: _add,
                  ),
                for (final p in people)
                  ListTile(
                    key: ValueKey(p.id),
                    leading: TitanAvatar(userId: p.id, name: p.name, size: 40),
                    title: Text(p.id == _me ? 'You' : p.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyBold),
                    trailing: p.isGroupAdmin ? Text('Group admin', style: AppText.bodySmall) : null,
                    onTap: () => _onPerson(p),
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: Text('Chat rules', style: AppText.bodyBold),
                  onTap: () => ChatRules.show(context),
                ),
                ListTile(
                  leading: Icon(Icons.logout_rounded, color: AppColors.bear),
                  title: Text('Leave group', style: AppText.bodyBold.copyWith(color: AppColors.bear)),
                  onTap: _leave,
                ),
              ]),
            ),
    );
  }
}
