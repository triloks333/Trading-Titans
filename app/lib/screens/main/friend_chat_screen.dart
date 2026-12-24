import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel, Supabase;
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/chat_archive.dart';
import '../../services/churn_telemetry_service.dart';
import '../../services/friend_chat_service.dart';
import '../../services/friends_service.dart';
import '../../services/notification_service.dart';
import '../../services/voice_recorder.dart';
import '../../widgets/app_network_image.dart';
import '../../widgets/chat_image_viewer.dart';
import '../../widgets/chat_rules.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/error_state.dart';
import '../../widgets/plan_badge.dart';
import '../../widgets/swipe_to_reply.dart';
import '../../widgets/titan_avatar.dart';
import '../../widgets/voice_message_bubble.dart';
import 'friend_group_screens.dart';
import 'user_profile_screen.dart';

/// "Asha is typing…", "Asha and Ravi are typing…", "3 friends are typing…".
String typingLabel(List<String> names) => switch (names) {
      [] => '',
      [final a] => '$a is typing…',
      [final a, final b] => '$a and $b are typing…',
      _ => '${names.length} people are typing…',
    };

/// Reactions as shown under a message: each emoji once with its count, most used first.
List<(String, int)> reactionCounts(List<FriendReaction> reactions) {
  final counts = <String, int>{};
  for (final r in reactions) {
    counts[r.emoji] = (counts[r.emoji] ?? 0) + 1;
  }
  return [for (final e in counts.entries) (e.key, e.value)]..sort((a, b) => b.$2.compareTo(a.$2));
}

/// The "@na" being typed just before the cursor, without the @. Null when no tag
/// is being typed.
String? tagBeingTyped(String text, int cursor) {
  if (cursor < 0 || cursor > text.length) return null;
  return RegExp(r'(?:^|\s)@([^@\n]{0,30})$').firstMatch(text.substring(0, cursor))?.group(1);
}

/// The people tagged in [body]. Longer names win, so "@Asha Rao" is not also Asha.
List<ChatPerson> taggedIn(String body, List<ChatPerson> people) {
  var rest = body.toLowerCase();
  final found = <ChatPerson>[];
  for (final p in [...people]..sort((a, b) => b.name.length.compareTo(a.name.length))) {
    final tag = RegExp('@${RegExp.escape(p.name.toLowerCase())}(?![\\p{L}\\p{N}_])', unicode: true);
    if (!rest.contains(tag)) continue;
    // Two people with one name are both tagged.
    found.addAll(people.where((x) => x.name.toLowerCase() == p.name.toLowerCase() && !found.contains(x)));
    rest = rest.replaceAll(tag, ' ');
  }
  return found;
}

/// Something I sent that the server has not confirmed yet.
class _Outgoing {
  _Outgoing(this.message, this.send);
  final FriendMessage message;
  final Future<String> Function() send;
  String? error;
}

/// Opens a chat. True when it was left or closed, so the list should reload.
Future<void> openFriendChat(BuildContext context, FriendChat chat) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => FriendChatScreen(chat: chat)));

/// One chat, WhatsApp style: with a friend, or a group.
///
/// Every rule is enforced by the database.
class FriendChatScreen extends StatefulWidget {
  const FriendChatScreen({super.key, required this.chat});
  final FriendChat chat;

  @override
  State<FriendChatScreen> createState() => _FriendChatScreenState();
}

class _FriendChatScreenState extends State<FriendChatScreen> with WidgetsBindingObserver {
  static const _hiddenKey = 'friends_chat_hidden_ids';
  static final _link = RegExp(r'https?://[^\s]+', caseSensitive: false);

  final _chat = FriendChatService.instance;
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _player = VoicePlayer();
  final Map<String, TapGestureRecognizer> _links = {};

  /// Newest first.
  List<FriendMessage> _messages = const [];
  final List<_Outgoing> _outgoing = [];
  Set<String> _hidden = {};
  late FriendChat _info = widget.chat;

  /// Everyone in the chat, me first.
  List<ChatPerson> _people = const [];

  /// The tag being typed in a group, or null.
  String? _tagQuery;
  FriendMessage? _replyingTo;
  FriendMessage? _editing;
  Object? _error;
  bool _loading = true;
  bool _loadingOlder = false;
  bool _noMore = false;
  bool _awayFromEnd = false;

  /// The oldest message that was unread on opening; the divider sits above it.
  String? _firstUnreadId;

  RealtimeChannel? _channel;
  final Map<String, DateTime> _typing = {};
  Timer? _typingTick;
  Timer? _refreshSoon;

  // Recording.
  VoiceRecorder? _recorder;
  bool _recording = false;
  bool _holding = false;
  double _holdDrag = 0;
  Timer? _recordTick;

  String? get _me => context.read<AuthService>().user?.id;
  String get _id => widget.chat.id;
  bool get _isGroup => widget.chat.isGroup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FriendChatService.openChatId = _id;
    _text.addListener(_onTyped);
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (FriendChatService.openChatId == _id) FriendChatService.openChatId = null;
    final channel = _channel;
    if (channel != null) Supabase.instance.client.removeChannel(channel);
    _typingTick?.cancel();
    _refreshSoon?.cancel();
    _recordTick?.cancel();
    final recorder = _recorder;
    if (recorder != null) {
      unawaited((_recording ? recorder.cancel() : Future<void>.value()).whenComplete(recorder.dispose));
    }
    _player.dispose();
    for (final l in _links.values) {
      l.dispose();
    }
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Realtime misses what arrives while the phone is asleep.
    if (state == AppLifecycleState.resumed) _load();
    if (state == AppLifecycleState.paused && _recording) _cancelRecording();
  }

  // ── Loading ──────────────────────────────────────────────────────────────

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final (info, page, people) = await (_chat.chat(_id), _chat.page(_id), _chat.people(_id)).wait;
      if (!mounted) return;
      final feed = page.messages;
      setState(() {
        _hidden = (prefs.getStringList(_hiddenKey) ?? const []).toSet();
        if (_loading && (info?.unread ?? 0) > 0) {
          final unread = feed.where((m) => m.userId != _me && !m.isDeleted && !m.isSystem).take(info!.unread);
          _firstUnreadId = unread.lastOrNull?.id;
        }
        _info = info ?? _info;
        _people = people;
        final oldest = feed.lastOrNull?.createdAt;
        _messages = [
          ...feed,
          if (oldest != null && page.more)
            for (final m in _messages)
              if (m.createdAt.isBefore(oldest)) m,
        ];
        _noMore = !page.more;
        _loading = false;
        _error = null;
      });
      _channel ??= _chat.subscribe(_id, onMessage: _onMessageEvent, onState: _onState);
      _markRead();
    } catch (e) {
      if (!mounted) return;
      final cause = e is ParallelWaitError ? _firstError(e.errors) : e;
      setState(() {
        _loading = false;
        // Removed from the group, or no longer friends: nothing here is mine to read.
        if (_messages.isEmpty || '$cause'.contains('not in this chat')) _error = cause;
      });
    }
  }

  static Object? _firstError(Object? errors) => switch (errors) {
        (final AsyncError? a, final AsyncError? b, final AsyncError? c) => (a ?? b ?? c)?.error,
        _ => errors,
      };

  Future<void> _loadOlder() async {
    if (_loadingOlder || _noMore || _messages.isEmpty) return;
    _loadingOlder = true;
    try {
      final older = await _chat.page(_id, before: _messages.last.createdAt);
      if (!mounted) return;
      final known = {for (final m in _messages) m.id};
      setState(() {
        _messages = [..._messages, for (final m in older.messages) if (!known.contains(m.id)) m];
        _noMore = !older.more;
      });
    } catch (_) {
      // Scrolling again retries.
    } finally {
      _loadingOlder = false;
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 400) _loadOlder();
    final away = _scroll.offset > 500;
    if (away != _awayFromEnd) setState(() => _awayFromEnd = away);
  }

  /// Puts a message in its place, or replaces the copy already there.
  void _put(FriendMessage m) {
    final next = [for (final x in _messages) if (x.id != m.id) x];
    final at = next.indexWhere((x) => x.createdAt.isBefore(m.createdAt));
    next.insert(at == -1 ? next.length : at, m);
    _messages = next;
  }

  /// Messages arrive for every chat I am in; this screen shows one.
  void _onMessageEvent(String id, String? chatId, String userId) {
    if (chatId == _id || chatId == null && !_isGroup && (userId == _me || userId == widget.chat.otherUserId)) {
      _onRemote(id);
    }
  }

  Future<void> _onRemote(String id) async {
    try {
      final m = await _chat.fetchOne(_id, id);
      if (m == null || !mounted) return;
      // An old message someone reacted to, further back than I have scrolled.
      if (_messages.isNotEmpty && !_noMore && m.createdAt.isBefore(_messages.last.createdAt)) return;
      setState(() {
        _put(m);
        _typing.remove(m.userId);
      });
      if (m.userId != _me) _markRead();
      // Someone joined, left, or the group has a new name.
      if (m.isSystem) unawaited(_load());
    } catch (_) {
      // The next load picks it up.
    }
  }

  void _onState(String chatId, String userId, DateTime? typingAt) {
    if (!mounted || chatId != _id || userId == _me) return;
    if (typingAt != null && DateTime.now().difference(typingAt).abs() < const Duration(seconds: 7)) {
      setState(() => _typing[userId] = DateTime.now());
      _typingTick ??= Timer.periodic(const Duration(seconds: 2), (t) {
        final now = DateTime.now();
        setState(() => _typing.removeWhere((_, at) => now.difference(at) > const Duration(seconds: 6)));
        if (_typing.isEmpty) {
          t.cancel();
          _typingTick = null;
        }
      });
      return;
    }
    // Someone read the chat: update the ticks, once for a burst of these.
    _refreshSoon?.cancel();
    _refreshSoon = Timer(const Duration(milliseconds: 1200), () async {
      try {
        final feed = await _chat.feed(_id);
        if (mounted) setState(() => feed.forEach(_put));
      } catch (_) {}
    });
  }

  void _markRead() {
    if (_messages.isNotEmpty && WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused) {
      unawaited(_chat.markRead(_id, _messages.first.createdAt));
      unawaited(NotificationService.instance.clearFriendChatAlerts(_id, _info.name));
    }
  }

  void _tell(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _try(Future<void> Function() action, {String? done}) async {
    try {
      await action();
      if (done != null) _tell(done);
      return true;
    } on FriendsException catch (e) {
      _tell(e.message);
      return false;
    }
  }

  // ── Sending ──────────────────────────────────────────────────────────────

  bool _hadText = false;
  void _onTyped() {
    final has = _text.text.trim().isNotEmpty;
    if (has && _editing == null) _chat.typing(_id);
    final tag = _isGroup && _editing == null ? tagBeingTyped(_text.text, _text.selection.baseOffset) : null;
    if (has != _hadText || tag != _tagQuery) {
      setState(() {
        _hadText = has;
        _tagQuery = tag;
      });
    }
  }

  Future<void> _deliver(_Outgoing o) async {
    setState(() => o.error = null);
    try {
      final id = await o.send();
      final sent = await _chat.fetchOne(_id, id).catchError((_) => null);
      if (!mounted) return;
      setState(() {
        _outgoing.remove(o);
        if (sent != null) _put(sent);
      });
    } on FriendsException catch (e) {
      if (mounted) setState(() => o.error = e.message);
    }
  }

  /// Shows the message at once and sends it behind the scenes.
  void _enqueue({
    required String kind,
    String? body,
    int? durationMs,
    required Future<String> Function(String? replyTo) send,
  }) {
    final reply = _replyingTo;
    final o = _Outgoing(
      FriendMessage(
        id: 'sending-${DateTime.now().microsecondsSinceEpoch}',
        userId: _me ?? '',
        kind: kind,
        createdAt: DateTime.now(),
        body: body,
        durationMs: durationMs,
        replyToId: reply?.id,
        replyAuthorName: reply == null ? null : _nameOf(reply),
        replyBody: reply?.body,
        replyKind: reply?.kind,
      ),
      () => send(reply?.id),
    );
    setState(() {
      _outgoing.insert(0, o);
      _replyingTo = null;
      _firstUnreadId = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_deliver(o));
  }

  List<String> _tags(String body) =>
      _isGroup ? [for (final p in taggedIn(body, _people)) if (p.id != _me) p.id] : const [];

  Future<void> _sendText() async {
    final body = _text.text.trim();
    if (body.isEmpty) return;
    ChurnTelemetryService.instance.recordButtonTap('friends_chat_send');
    final editing = _editing;
    if (editing != null) {
      if (body != editing.body && !await _try(() => _chat.edit(editing.id, body))) return;
      _stopEditing();
      await _onRemote(editing.id);
      return;
    }
    if (!await ChatRules.agree(context) || !mounted) return;
    _text.clear();
    final tags = _tags(body);
    _enqueue(kind: 'text', body: body, send: (reply) => _chat.sendText(_id, body, replyToId: reply, mentions: tags));
  }

  Future<void> _pickPhoto() async {
    if (!await ChatRules.agree(context) || !mounted) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _action(Icons.photo_camera_outlined, 'Take a photo', () => Navigator.pop(sheet, ImageSource.camera)),
          _action(Icons.photo_library_outlined, 'Choose from gallery', () => Navigator.pop(sheet, ImageSource.gallery)),
        ]),
      ),
    );
    if (source == null) return;
    try {
      final picked = await ImagePicker().pickImage(source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 80);
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      final ext = picked.name.split('.').last.toLowerCase();
      if (!mounted) return;
      final caption = _editing == null ? _text.text.trim() : '';
      if (caption.isNotEmpty) _text.clear();
      final tags = _tags(caption);
      _enqueue(
        kind: 'image',
        body: caption.isEmpty ? null : caption,
        send: (reply) => _chat.sendImage(_id, bytes,
            extension: const {'png', 'webp'}.contains(ext) ? ext : 'jpg',
            caption: caption.isEmpty ? null : caption,
            replyToId: reply,
            mentions: tags),
      );
    } on PlatformException {
      _tell('Allow camera or photo access in your phone\'s settings to send photos.');
    }
  }

  // ── Voice ────────────────────────────────────────────────────────────────

  /// [hold] is press-and-hold: let go to send, slide left to cancel. A tap
  /// records hands-free, with buttons to delete or send.
  Future<void> _startRecording({required bool hold}) async {
    if (_recording) return;
    ChurnTelemetryService.instance.recordButtonTap('friends_chat_mic');
    _holding = hold;
    _holdDrag = 0;
    if (!await ChatRules.agree(context) || !mounted) return;
    final recorder = _recorder ??= VoiceRecorder();
    try {
      await _player.stop();
      if (!await recorder.allowed()) {
        _tell('Allow the microphone in your phone\'s settings to send voice messages.');
        return;
      }
      // The permission prompt interrupts a hold; do not record a released button.
      if (!mounted || (hold && !_holding)) return;
      await recorder.start();
    } catch (e) {
      debugPrint('Recording failed to start: $e');
      _tell('The microphone could not be started.');
      return;
    }
    if (!mounted) return;
    if (hold && !_holding) return recorder.cancel();
    HapticFeedback.mediumImpact();
    setState(() => _recording = true);
    _recordTick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (recorder.elapsed >= FriendChatService.maxVoice) {
        _finishRecording();
      } else {
        setState(() {});
      }
    });
  }

  void _endHold() {
    if (!_holding) return;
    _holding = false;
    if (!_recording) return;
    _holdDrag < -90 ? _cancelRecording() : _finishRecording();
  }

  Future<void> _cancelRecording() async {
    _recordTick?.cancel();
    if (!_recording) return;
    setState(() => _recording = _holding = false);
    HapticFeedback.lightImpact();
    await _recorder?.cancel();
  }

  Future<void> _finishRecording() async {
    _recordTick?.cancel();
    if (!_recording) return;
    setState(() => _recording = _holding = false);
    try {
      final clip = await _recorder?.stop();
      if (!mounted) return;
      if (clip == null || clip.durationMs < 700) {
        _tell('Hold the mic a little longer to record.');
        return;
      }
      _enqueue(
        kind: 'voice',
        durationMs: clip.durationMs,
        send: (reply) => _chat.sendVoice(_id, clip.bytes, durationMs: clip.durationMs, replyToId: reply),
      );
    } catch (e) {
      debugPrint('Recording failed to finish: $e');
      _tell('That recording could not be saved.');
    }
  }

  // ── Message actions ──────────────────────────────────────────────────────

  void _reply(FriendMessage m) {
    if (_editing != null) _stopEditing();
    setState(() => _replyingTo = m);
    _focus.requestFocus();
  }

  void _startEditing(FriendMessage m) {
    setState(() {
      _replyingTo = null;
      _editing = m;
    });
    _text.text = m.body ?? '';
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
    _focus.requestFocus();
  }

  void _stopEditing() {
    setState(() => _editing = null);
    _text.clear();
  }

  Future<void> _react(FriendMessage m, String emoji) async {
    final mine = m.reactions.where((r) => r.userId == _me).firstOrNull?.emoji;
    if (await _try(() => _chat.react(m.id, mine == emoji ? null : emoji))) await _onRemote(m.id);
  }

  Future<void> _hide(FriendMessage m) async {
    setState(() => _hidden = {..._hidden, m.id});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_hiddenKey, _hidden.toList());
    if (m.onlyOnPhone) await _chat.forget(_id, m.id);
  }

  Future<void> _report(FriendMessage m) async {
    final reason = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Text('Our team will see this message. ${_nameOf(m)} won\'t be told.', style: AppText.body),
          ),
          for (final r in const ['Spam or scam', 'Abuse or harassment', 'Inappropriate photo or voice message', 'Something else'])
            _action(Icons.flag_outlined, r, () => Navigator.pop(sheet, r)),
        ]),
      ),
    );
    if (reason != null) await _try(() => _chat.report(m.id, reason), done: 'Reported. Our team will take a look.');
  }

  Future<void> _block(FriendMessage m) async {
    final name = _nameOf(m);
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Block $name?'),
        content: const Text('You\'ll stop being friends and can\'t message each other. You won\'t see their messages in groups either. They won\'t be told.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text('Block', style: TextStyle(color: AppColors.bear))),
        ],
      ),
    );
    if (yes != true) return;
    final done = await _try(() => FriendsService.instance.block(m.userId), done: '$name is blocked.');
    if (!done || !mounted) return;
    // Their one-to-one chat closes; a group goes on without their messages.
    _isGroup ? unawaited(_load()) : Navigator.of(context).pop();
  }

  Future<void> _showReads(FriendMessage m) async {
    final reads = _chat.reads(m.id);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.6),
          child: FutureBuilder(
            future: reads,
            builder: (_, snap) {
              if (snap.hasError) {
                return const Padding(padding: EdgeInsets.all(AppSpacing.xl), child: Text('That could not be loaded.'));
              }
              final rows = snap.data;
              if (rows == null) return const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
              return ListView(shrinkWrap: true, children: [
                for (final (title, read) in const [('Read by', true), ('Not read yet', false)])
                  if (rows.any((r) => r.read == read)) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, 4),
                      child: Text(title, style: AppText.sectionLabel),
                    ),
                    for (final r in rows.where((r) => r.read == read))
                      ListTile(
                        leading: TitanAvatar(userId: r.userId, name: r.name),
                        title: Text(r.name, style: AppText.bodyBold),
                        trailing: Icon(read ? Icons.done_all_rounded : Icons.done_rounded,
                            size: 18, color: read ? AppColors.goldMid : AppColors.ink4),
                      ),
                  ],
              ]);
            },
          ),
        ),
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap, {bool danger = false}) => ListTile(
        leading: Icon(icon, color: danger ? AppColors.bear : AppColors.ink3),
        title: Text(label, style: AppFonts.sans(size: 15, color: danger ? AppColors.bear : AppColors.ink)),
        onTap: onTap,
      );

  Future<void> _showActions(FriendMessage m) async {
    HapticFeedback.mediumImpact();
    final mine = m.userId == _me;
    // The server no longer has it, so nothing that needs the server can work.
    final live = !m.isDeleted && !m.onlyOnPhone;
    final myEmoji = m.reactions.where((r) => r.userId == _me).firstOrNull?.emoji;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) {
        VoidCallback then(void Function() next) => () {
              Navigator.pop(sheet);
              next();
            };
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (live)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    for (final e in FriendChatService.emojis)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: e == myEmoji,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            onTap: then(() => _react(m, e)),
                            child: Container(
                              height: 44,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                  color: e == myEmoji ? AppColors.goldPale : null,
                                  borderRadius: BorderRadius.circular(AppRadius.pill)),
                              child: Text(e, style: const TextStyle(fontSize: 24)),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              if (live) _action(Icons.reply_rounded, 'Reply', then(() => _reply(m))),
              if (!m.isDeleted && (m.body ?? '').isNotEmpty)
                _action(Icons.copy_rounded, 'Copy text', then(() {
                  Clipboard.setData(ClipboardData(text: m.body!));
                  _tell('Copied.');
                })),
              if (mine && live && m.canEdit) _action(Icons.edit_outlined, 'Edit', then(() => _startEditing(m))),
              if (mine && live) _action(Icons.info_outline_rounded, 'Who has read this', then(() => _showReads(m))),
              _action(Icons.visibility_off_outlined, 'Delete for me', then(() => _hide(m))),
              if ((mine || _isGroup && _info.amAdmin && !m.isBroadcast) && live)
                _action(Icons.delete_outline_rounded, 'Delete for everyone', then(() async {
                  if (await _try(() => _chat.delete(m.id))) await _onRemote(m.id);
                }), danger: true),
              if (!mine) ...[
                if (live) _action(Icons.flag_outlined, 'Report', then(() => _report(m)), danger: true),
                _action(Icons.block_rounded, 'Block ${_nameOf(m)}', then(() => _block(m)), danger: true),
              ],
            ]),
          ),
        );
      },
    );
  }

  Future<void> _showMute() async {
    final muted = _info.isMuted;
    // A record, so "turn on" (null) and closing the sheet stay apart.
    final choice = await showModalBottomSheet<(Duration?, String)>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_isGroup ? 'Group alerts' : 'Chat alerts', style: AppText.cardTitle),
          Text(muted ? 'Muted' : 'You get an alert for every message', style: AppText.bodySmall),
          if (muted)
            _action(Icons.notifications_active_outlined, 'Turn alerts back on',
                () => Navigator.pop(sheet, (null, 'Alerts are on.'))),
          for (final (label, d) in const [
            ('Mute for 8 hours', Duration(hours: 8)),
            ('Mute for 1 week', Duration(days: 7)),
            ('Mute always', Duration(days: 3650)),
          ])
            _action(Icons.notifications_off_outlined, label, () => Navigator.pop(sheet, (d, 'Muted. Messages still arrive here.'))),
        ]),
      ),
    );
    if (choice == null) return;
    await _try(() async {
      await _chat.mute(_id, choice.$1);
      final info = await _chat.chat(_id);
      if (mounted && info != null) setState(() => _info = info);
    }, done: choice.$2);
  }

  /// The friend's profile, or who is in the group.
  Future<void> _openInfo() async {
    if (!_isGroup) return openUserProfile(context, widget.chat.otherUserId ?? '');
    final left = await Navigator.of(context)
        .push(MaterialPageRoute<bool>(builder: (_) => FriendGroupScreen(chat: _info)));
    if (!mounted) return;
    left == true ? Navigator.of(context).pop() : unawaited(_load());
  }

  // ── Drawing ──────────────────────────────────────────────────────────────

  String _nameOf(FriendMessage m) => m.userId == _me ? 'You' : m.authorName;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.parchment,
        appBar: _header(),
        body: _content(),
      );

  Widget _content() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return ErrorState(
        message: _error is FriendsException ? '$_error' : 'We couldn\'t load this chat. Please try again.',
        error: _error,
        screen: 'friend_chat',
        onRetry: () {
          setState(() => _loading = true);
          _load();
        },
      );
    }
    final blocked = FriendsService.instance.blockedIds;
    final visible = [
      for (final m in _messages)
        // The server leaves out people I blocked; this phone's copy has to do it here.
        if (!_hidden.contains(m.id) && !(m.onlyOnPhone && blocked.contains(m.userId))) m,
    ];
    return Column(children: [
      Expanded(
        child: visible.isEmpty && _outgoing.isEmpty
            ? EmptyState(
                icon: Icons.waving_hand_outlined,
                title: 'Say hello to ${_info.name}',
                message: 'Only the two of you can read what you send here.',
              )
            : Stack(children: [
                _list(visible),
                if (_awayFromEnd)
                  Positioned(
                    right: AppSpacing.md,
                    bottom: AppSpacing.md,
                    child: FloatingActionButton.small(
                      heroTag: null,
                      tooltip: 'Go to the newest message',
                      backgroundColor: AppColors.pureWhite,
                      foregroundColor: AppColors.ink2,
                      onPressed: () => _scroll.animateTo(0,
                          duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                      child: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                  ),
              ]),
      ),
      if (_tagQuery != null) _tagList(_tagQuery!),
      _composer(),
    ]);
  }

  AppBar _header() {
    final names = {for (final p in _people) p.id: p.name};
    final typing = [for (final id in _typing.keys) names[id]].nonNulls.toList();
    final subtitle = typing.isNotEmpty
        ? (_isGroup ? typingLabel(typing) : 'typing…')
        : _isGroup
            ? _people.isEmpty
                ? '${_info.memberCount} people'
                : _people.map((p) => p.id == _me ? 'You' : p.name.split(' ').first).join(', ')
            : 'Tap to see profile';
    return AppBar(
      titleSpacing: 0,
      centerTitle: false,
      backgroundColor: AppColors.pureWhite,
      shape: Border(bottom: BorderSide(color: AppColors.birch)),
      title: InkWell(
        onTap: _openInfo,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            if (_isGroup)
              const GroupAvatar(size: 38)
            else
              TitanAvatar(userId: _info.otherUserId, name: _info.name, size: 38),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_info.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.cardTitle),
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.sans(size: 12, color: typing.isNotEmpty ? AppColors.bull : AppColors.ink3)),
              ]),
            ),
          ]),
        ),
      ),
      actions: [
        IconButton(
          tooltip: _info.isMuted ? 'This chat is muted' : 'Mute this chat',
          icon: Icon(_info.isMuted ? Icons.notifications_off_rounded : Icons.notifications_active_outlined,
              size: 20, color: _info.isMuted ? AppColors.bear : AppColors.ink3),
          onPressed: _showMute,
        ),
        IconButton(
          tooltip: 'Chat rules',
          icon: Icon(Icons.shield_outlined, size: 20, color: AppColors.ink3),
          onPressed: () => ChatRules.show(context),
        ),
      ],
    );
  }

  /// Who can be tagged, while a tag is being typed.
  Widget _tagList(String query) {
    final q = query.toLowerCase();
    final people = [
      for (final p in _people)
        if (p.id != _me && (p.name.toLowerCase().startsWith(q) || p.name.toLowerCase().contains(' $q'))) p,
    ];
    final everyone = 'everyone'.startsWith(q);
    if (people.isEmpty && !everyone) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(color: AppColors.pureWhite, border: Border(top: BorderSide(color: AppColors.birch))),
      child: Material(
        type: MaterialType.transparency,
        child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
          if (everyone)
            ListTile(
              dense: true,
              leading: const GroupAvatar(size: 32),
              title: Text('@everyone', style: AppText.bodyBold),
              subtitle: const Text('Tags the whole group'),
              onTap: () => _insertTag('everyone'),
            ),
          for (final p in people)
            ListTile(
              dense: true,
              leading: TitanAvatar(userId: p.id, name: p.name, size: 32),
              title: Text(p.name, style: AppText.bodyBold),
              onTap: () => _insertTag(p.name),
            ),
        ]),
      ),
    );
  }

  void _insertTag(String name) {
    final cursor = _text.selection.baseOffset;
    final typed = _tagQuery;
    if (typed == null || cursor < 0) return;
    final before = '${_text.text.substring(0, cursor - typed.length)}$name ';
    _text.value = TextEditingValue(
      text: before + _text.text.substring(cursor),
      selection: TextSelection.collapsed(offset: before.length),
    );
    _focus.requestFocus();
  }

  Widget _list(List<FriendMessage> visible) {
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
      itemCount: _outgoing.length + visible.length,
      itemBuilder: (_, i) {
        final o = i < _outgoing.length ? _outgoing[i] : null;
        final m = o?.message ?? visible[i - _outgoing.length];
        final olderAt = i + 1 - _outgoing.length;
        final older = i + 1 < _outgoing.length
            ? _outgoing[i + 1].message
            : olderAt < visible.length
                ? visible[olderAt]
                : null;
        final newDay = older == null || !DateUtils.isSameDay(older.createdAt, m.createdAt);
        return Column(key: ValueKey(m.id), children: [
          if (newDay) _chip(_dayLabel(m.createdAt)),
          if (m.id == _firstUnreadId) _chip('New messages', strong: true),
          if (m.isSystem)
            _chip(m.systemText(_me))
          else
            _bubble(m, firstOfRun: newDay || older.isSystem || older.userId != m.userId, outgoing: o),
          if (m.onlyOnPhone && (olderAt < 2 || !visible[olderAt - 2].onlyOnPhone)) _chip(ChatArchive.phoneOnlyNote),
        ]);
      },
    );
  }

  Widget _chip(String label, {bool strong = false}) => Container(
        margin: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
            color: strong ? AppColors.goldPale : AppColors.birch.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(12)),
        child: Text(label,
            textAlign: TextAlign.center,
            style: AppFonts.sans(size: 11, weight: FontWeight.w600, color: strong ? AppColors.goldDeep : AppColors.ink3)),
      );

  static String _dayLabel(DateTime at) {
    final days = DateUtils.dateOnly(DateTime.now()).difference(DateUtils.dateOnly(at)).inDays;
    if (days <= 0) return 'Today';
    if (days == 1) return 'Yesterday';
    return DateFormat(days < 7 ? 'EEEE' : 'd MMM yyyy').format(at);
  }

  Widget _bubble(FriendMessage m, {required bool firstOfRun, _Outgoing? outgoing}) {
    final mine = m.userId == _me;
    final body = m.body ?? '';
    const r = Radius.circular(12), tail = Radius.circular(4);
    final failed = outgoing?.error;

    Widget bubble = GestureDetector(
      onLongPress: outgoing == null ? () => _showActions(m) : null,
      onTap: failed == null ? null : () => _retry(outgoing!),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.76),
        decoration: BoxDecoration(
          color: mine ? AppColors.goldPale : AppColors.pureWhite,
          border: Border.all(color: failed != null ? AppColors.bear : mine ? AppColors.goldBorder : AppColors.birch),
          borderRadius:
              BorderRadius.only(topLeft: r, topRight: r, bottomLeft: mine ? r : tail, bottomRight: mine ? tail : r),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_isGroup && !mine && firstOfRun)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                  child: Text(m.authorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.sans(size: 12.5, weight: FontWeight.w600, color: AppColors.goldMid)),
                ),
                if (m.authorIsAdmin) ...[
                  const SizedBox(width: 5),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: AppCard.badge(AppColors.imperialGold),
                    child: Text('ADMIN', style: AppText.badge.copyWith(fontSize: 8.5, color: Colors.white)),
                  ),
                ],
                const SizedBox(width: 4),
                PlanBadge(tier: m.authorTier, compact: true),
              ]),
            ),
          if (m.isBroadcast && !m.isDeleted)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.campaign_outlined, size: 13, color: AppColors.ink4),
                const SizedBox(width: 4),
                Flexible(child: Text('Sent to all friends', style: AppFonts.sans(size: 11, color: AppColors.ink4))),
              ]),
            ),
          if (m.replyToId != null && !m.isDeleted) _quote(m.replyAuthorName, m.replySnippet),
          if (m.isDeleted)
            Text(mine ? 'You deleted this message' : 'This message was deleted',
                style: AppFonts.sans(size: 13, color: AppColors.ink4).copyWith(fontStyle: FontStyle.italic))
          else if (outgoing != null && !m.isImage && m.isVoice)
            _placeholder(Icons.mic_rounded, 'Voice message · ${clockLabel(Duration(milliseconds: m.durationMs ?? 0))}')
          else if (outgoing != null && m.isImage)
            _placeholder(Icons.photo_outlined, 'Photo')
          else if (m.isImage && m.mediaPath != null)
            _photo(m)
          else if (m.isVoice && m.mediaPath != null)
            VoiceMessageBubble(message: m, player: _player)
          else if (m.kind != 'text')
            _placeholder(Icons.system_update_outlined, 'Update the app to see this message'),
          if (!m.isDeleted && body.isNotEmpty) _body(m),
          const SizedBox(height: 2),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Text(
                failed != null
                    ? 'Not sent · tap to retry'
                    : '${m.editedAt != null && !m.isDeleted ? 'edited · ' : ''}${DateFormat('HH:mm').format(m.createdAt)}',
                style: AppFonts.sans(size: 10.5, color: failed != null ? AppColors.bear : AppColors.ink4)),
            if (mine && !m.isDeleted && failed == null) ...[
              const SizedBox(width: 4),
              _ticks(m, sending: outgoing != null),
            ],
          ]),
        ]),
      ),
    );

    if (m.reactions.isNotEmpty) {
      bubble = Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [bubble, _reactions(m)],
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SwipeToReply(
        onReply: outgoing != null || m.isDeleted || m.onlyOnPhone ? null : () => _reply(m),
        child: mine
            ? Align(alignment: Alignment.centerRight, child: bubble)
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 36,
                  child: firstOfRun
                      ? Align(
                          alignment: Alignment.topLeft,
                          child: TitanAvatar(
                              userId: m.userId,
                              name: m.authorName,
                              size: 30,
                              onTap: () => openUserProfile(context, m.userId)),
                        )
                      : null,
                ),
                Flexible(child: bubble),
              ]),
      ),
    );
  }

  Future<void> _retry(_Outgoing o) async {
    final again = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Not sent'),
        content: Text(o.error ?? ''),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Delete')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Try again')),
        ],
      ),
    );
    if (!mounted || again == null) return;
    again ? unawaited(_deliver(o)) : setState(() => _outgoing.remove(o));
  }

  Widget _placeholder(IconData icon, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 18, color: AppColors.ink4),
        const SizedBox(width: 6),
        Flexible(child: Text(label, style: AppText.body)),
      ]);

  Widget _ticks(FriendMessage m, {required bool sending}) {
    final (icon, color, label) = sending
        ? (Icons.schedule_rounded, AppColors.ink4, 'Sending')
        : switch (m.readState) {
            ReadState.sent => (Icons.done_rounded, AppColors.ink4, 'Sent'),
            ReadState.readBySome => (Icons.done_all_rounded, AppColors.ink4, 'Read by ${m.readCount} of ${m.friendCount}'),
            ReadState.readByAll => (Icons.done_all_rounded, AppColors.goldMid, _isGroup ? 'Read by everyone' : 'Read'),
          };
    return Icon(icon, size: 14, color: color, semanticLabel: label);
  }

  Widget _reactions(FriendMessage m) => Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Material(
          color: AppColors.cream,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: () => _showReactions(m),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                [for (final (e, n) in reactionCounts(m.reactions)) n > 1 ? '$e $n' : e].join('  '),
                style: AppFonts.sans(size: 13, color: AppColors.ink2),
              ),
            ),
          ),
        ),
      );

  Future<void> _showReactions(FriendMessage m) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            for (final r in m.reactions)
              ListTile(
                leading: TitanAvatar(userId: r.userId, name: r.name),
                title: Text(r.userId == _me ? 'You' : r.name, style: AppText.bodyBold),
                subtitle: r.userId == _me ? const Text('Tap to remove') : null,
                trailing: Text(r.emoji, style: const TextStyle(fontSize: 22)),
                onTap: r.userId != _me
                    ? null
                    : () {
                        Navigator.pop(sheet);
                        _react(m, r.emoji);
                      },
              ),
          ]),
        ),
      );

  Widget _quote(String? author, String snippet) => Container(
        margin: const EdgeInsets.only(top: 2, bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 4),
        decoration: BoxDecoration(
            color: AppColors.cream, border: Border(left: BorderSide(color: AppColors.goldMid, width: 3))),
        child: _quoteText(author, snippet),
      );

  Widget _quoteText(String? author, String snippet) =>
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (author != null)
          Text(author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppFonts.sans(size: 11.5, weight: FontWeight.w600, color: AppColors.goldMid)),
        Text(snippet, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppFonts.sans(size: 12, color: AppColors.ink3)),
      ]);

  Widget _body(FriendMessage m) {
    final body = m.body!;
    final style = AppFonts.sans(size: 14.5, color: AppColors.ink, height: 1.35);
    // Tags of real members, longest first, and links.
    final names = [for (final p in m.mentions) p.name, if (_isGroup) 'everyone']
      ..sort((a, b) => b.length.compareTo(a.length));
    final marks = RegExp([
      _link.pattern,
      if (names.isNotEmpty) '@(?:${names.map(RegExp.escape).join('|')})',
    ].join('|'), caseSensitive: false);
    final spans = <InlineSpan>[];
    var end = 0;
    for (final match in marks.allMatches(body)) {
      final text = match[0]!;
      final uri = text.startsWith('@') ? null : Uri.tryParse(text);
      if (uri == null && !text.startsWith('@')) continue;
      spans
        ..add(TextSpan(text: body.substring(end, match.start)))
        ..add(uri == null
            ? TextSpan(text: text, style: TextStyle(color: AppColors.goldMid, fontWeight: FontWeight.w700))
            : TextSpan(
                text: text,
                recognizer: _links[text] ??= TapGestureRecognizer()
                  ..onTap = () => launchUrl(uri, mode: LaunchMode.externalApplication),
                style: TextStyle(color: AppColors.goldMid, decoration: TextDecoration.underline)));
      end = match.end;
    }
    spans.add(TextSpan(text: body.substring(end)));
    return Text.rich(TextSpan(style: style, children: spans));
  }

  Widget _photo(FriendMessage m) => FutureBuilder<String?>(
        future: _chat.mediaUrl(m.mediaPath!),
        builder: (_, snap) {
          final url = snap.data;
          if (url == null) {
            return SizedBox(
              width: 200,
              height: 180,
              child: Center(
                child: snap.connectionState == ConnectionState.done
                    ? Icon(Icons.broken_image_outlined, color: AppColors.ink4)
                    : const CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Semantics(
              button: true,
              label: 'Photo from ${_nameOf(m)}',
              child: GestureDetector(
                onTap: () => ChatImageViewer.show(context,
                    imageUrl: url, caption: m.body, authorName: _nameOf(m), timestamp: m.createdAt),
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadius.sm), child: AppNetworkImage(url: url, height: 200)),
              ),
            ),
          );
        },
      );

  Widget _bar(IconData icon, Widget child, String closeLabel, VoidCallback onClose) => Container(
        padding: const EdgeInsets.only(left: 14),
        decoration: BoxDecoration(color: AppColors.goldPale, border: Border(bottom: BorderSide(color: AppColors.birch))),
        child: Row(children: [
          Icon(icon, size: 16, color: AppColors.goldMid),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: child),
          IconButton(tooltip: closeLabel, icon: Icon(Icons.close, size: 18, color: AppColors.ink4), onPressed: onClose),
        ]),
      );

  Widget _composer() => SafeArea(
        child: Container(
          decoration: BoxDecoration(color: AppColors.pureWhite, border: Border(top: BorderSide(color: AppColors.birch))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_editing case final m?)
              _bar(Icons.edit_outlined, _quoteText('Editing message', m.snippet), 'Cancel edit', _stopEditing),
            if (_replyingTo case final m?)
              _bar(Icons.reply_rounded, _quoteText('Replying to ${_nameOf(m)}', m.snippet), 'Cancel reply',
                  () => setState(() => _replyingTo = null)),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(child: _recording ? _recordingBar() : _input()),
                const SizedBox(width: AppSpacing.sm),
                _sendOrMic(),
              ]),
            ),
          ]),
        ),
      );

  Widget _input() {
    OutlineInputBorder border(Color c, [double w = 1]) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: c, width: w));
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      IconButton(
        tooltip: 'Send a photo',
        icon: Icon(Icons.image_outlined, color: AppColors.ink3),
        onPressed: _editing != null ? null : _pickPhoto,
      ),
      Expanded(
        child: TextField(
          controller: _text,
          focusNode: _focus,
          minLines: 1,
          maxLines: 5,
          maxLength: 4000,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            hintText: _editing != null ? 'Edit message' : _isGroup ? 'Message, or @ to tag someone' : 'Message ${_info.name}',
            border: border(AppColors.birch),
            enabledBorder: border(AppColors.birch),
            focusedBorder: border(AppColors.goldMid, 1.5),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
        ),
      ),
    ]);
  }

  Widget _recordingBar() {
    final elapsed = _recorder?.elapsed ?? Duration.zero;
    return SizedBox(
      height: 48,
      child: Row(children: [
        if (_holding)
          const SizedBox(width: AppSpacing.md)
        else
          IconButton(
              tooltip: 'Delete recording',
              icon: Icon(Icons.delete_outline_rounded, color: AppColors.bear),
              onPressed: _cancelRecording),
        Icon(Icons.fiber_manual_record_rounded, size: 12, color: AppColors.bear),
        const SizedBox(width: 6),
        Text(clockLabel(elapsed), style: AppFonts.mono(size: 14, color: AppColors.ink)),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: _holding
              ? Text(_holdDrag < -90 ? 'Let go to cancel' : '‹ Slide to cancel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppFonts.sans(size: 13, color: _holdDrag < -90 ? AppColors.bear : AppColors.ink4))
              : _LevelBars(level: _recorder!.level),
        ),
      ]),
    );
  }

  Widget _sendOrMic() {
    final mic = !_recording && !_hadText && _editing == null || _recording && _holding;
    final button = IconButton.filled(
      style: IconButton.styleFrom(
          backgroundColor: AppColors.imperialGold, foregroundColor: Colors.white, fixedSize: const Size(48, 48)),
      tooltip: mic ? 'Record a voice message' : _editing != null ? 'Save edit' : 'Send',
      icon: Icon(mic
          ? Icons.mic_rounded
          : _editing != null
              ? Icons.check_rounded
              : Icons.arrow_upward_rounded),
      onPressed: _recording ? _finishRecording : mic ? () => _startRecording(hold: false) : _sendText,
    );
    // Kept in the tree while holding, or the gesture would be lost mid-recording.
    return GestureDetector(
      onLongPressStart: mic ? (_) => _startRecording(hold: true) : null,
      onLongPressMoveUpdate: mic
          ? (d) {
              if (_recording) setState(() => _holdDrag = d.offsetFromOrigin.dx);
              _holdDrag = d.offsetFromOrigin.dx;
            }
          : null,
      onLongPressEnd: mic ? (_) => _endHold() : null,
      onLongPressCancel: mic ? () => _holding = _recording && _holding : null,
      child: button,
    );
  }
}

/// Bars that follow the voice while recording.
class _LevelBars extends StatefulWidget {
  const _LevelBars({required this.level});
  final Stream<double> level;

  @override
  State<_LevelBars> createState() => _LevelBarsState();
}

class _LevelBarsState extends State<_LevelBars> {
  final List<double> _levels = List.filled(24, 0, growable: true);
  late final StreamSubscription<double> _sub = widget.level.listen((v) => setState(() => _levels
    ..removeAt(0)
    ..add(v)));

  @override
  void initState() {
    super.initState();
    _sub;
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: Row(children: [
          for (final v in _levels)
            Expanded(
              child: Center(
                child: Container(
                  width: 3,
                  height: 4 + 24 * v,
                  decoration: BoxDecoration(color: AppColors.goldMid, borderRadius: BorderRadius.circular(2)),
                ),
              ),
            ),
        ]),
      );
}
