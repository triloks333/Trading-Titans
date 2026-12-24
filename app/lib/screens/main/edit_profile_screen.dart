import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/churn_telemetry_service.dart';
import '../../widgets/auth_kit.dart';
import '../../widgets/profile_photo_sheet.dart';
import '../../widgets/titan_avatar.dart';
import 'convert_account_screen.dart';
import 'settings_screen.dart';

/// Opens Edit profile. A guest is taken to create an account first.
Future<void> openEditProfile(BuildContext context) {
  ChurnTelemetryService.instance.recordButtonTap('open_edit_profile');
  final guest = context.read<AuthService>().isGuest;
  return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => guest ? const ConvertAccountScreen() : const EditProfileScreen()));
}

typedef ProfileSaver = Future<void> Function({required String name, required String bio, required String phone});

/// Photo, name, bio, phone number and sign-in email.
///
/// Name, bio and phone save together. The email is separate, because it only
/// changes once the link sent to the new address is opened.
class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({super.key, this.save, this.changeEmail, this.canChangeEmail});

  /// Replace the calls to [AuthService] (tests).
  final ProfileSaver? save;
  final Future<void> Function(String email)? changeEmail;
  final bool? canChangeEmail;

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  late final _auth = context.read<AuthService>();
  late final _name = TextEditingController(text: _auth.user?.name);
  late final _bio = TextEditingController(text: _auth.user?.bio);
  late final _phone = TextEditingController(text: _auth.user?.phone);
  late final _before = _values;
  bool _busy = false;
  bool _saved = false;
  String? _error;

  (String, String, String) get _values => (_name.text.trim(), _bio.text.trim(), _phone.text.trim());
  bool get _changed => _values != _before;

  @override
  void initState() {
    super.initState();
    _before; // the values to compare against are the ones it opened with
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  static String _text(Object e) => '$e'.replaceFirst('Exception: ', '');

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    if (_name.text.trim().length < 2) {
      setState(() => _error = 'Your name needs at least 2 characters.');
      return;
    }
    ChurnTelemetryService.instance.recordButtonTap('edit_profile_save');
    setState(() => (_busy = true, _error = null));
    try {
      final (name, bio, phone) = _values;
      await (widget.save ?? _auth.updateProfile)(name: name, bio: bio, phone: phone);
      if (!mounted) return;
      _say('Profile updated.');
      setState(() => _saved = true);
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = _text(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Discard your changes?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Discard')),
        ],
      ),
    );
    if (leave == true && mounted) {
      setState(() => _saved = true);
      Navigator.of(context).pop();
    }
  }

  Future<void> _changeEmail() async {
    ChurnTelemetryService.instance.recordButtonTap('edit_profile_change_email');
    final sentTo = await showDialog<String>(
      context: context,
      builder: (_) => _EmailDialog(current: _auth.user?.email ?? '', send: widget.changeEmail ?? _auth.changeEmail),
    );
    if (sentTo == null || !mounted) return;
    setState(() {});
    _say('We sent a link to $sentTo. Open it to finish the change.');
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    final user = auth.user;
    return PopScope(
      canPop: _saved || !_changed,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy) _confirmLeave();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(children: [
            settingsHeader(context, 'Edit profile', theme: false),
            Expanded(
              child: ListView(padding: const EdgeInsets.all(AppSpacing.lg), children: [
                Center(
                  child: TitanAvatar(
                    userId: user?.id,
                    name: user?.name.isNotEmpty == true ? user!.name : 'Titan',
                    size: 96,
                    onTap: () => showProfilePhotoSheet(context),
                  ),
                ),
                Center(
                  child: TextButton(onPressed: () => showProfilePhotoSheet(context), child: const Text('Change photo')),
                ),
                const SizedBox(height: AppSpacing.sm),
                _field('Name', _name, hint: 'Your name', max: 40, capitals: TextCapitalization.words, autofill: AutofillHints.name),
                _field('Bio', _bio,
                    hint: 'For example: Options learner from Pune',
                    note: 'Everyone can see your name, photo and bio.',
                    max: 120,
                    lines: 3,
                    capitals: TextCapitalization.sentences),
                _field('Phone number', _phone,
                    hint: '+91 98765 43210',
                    note: "Other members can't see this. We use it for payments, not for signing in.",
                    keyboard: TextInputType.phone,
                    autofill: AutofillHints.telephoneNumber),
                if (_error != null) ...[AuthError(_error!), const SizedBox(height: AppSpacing.md)],
                AuthPrimaryButton(label: 'Save changes', busy: _busy, onPressed: _changed ? _save : null),
                const SizedBox(height: AppSpacing.xl),
                Divider(color: AppColors.birch),
                const SizedBox(height: AppSpacing.md),
                _emailRow(auth),
                const SizedBox(height: AppSpacing.md),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Country, currency and theme', style: AppText.bodyBold),
                  trailing: Icon(Icons.chevron_right_rounded, color: AppColors.ink4),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PreferencesScreen())),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _emailRow(AuthService auth) {
    final canChange = widget.canChangeEmail ?? auth.canChangeEmail;
    final pending = auth.pendingEmail;
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Email', style: AppFonts.sans(size: 12, weight: FontWeight.w500, color: AppColors.ink3)),
          const SizedBox(height: 4),
          Text(auth.user?.email ?? '', style: AppFonts.sans(size: 15, color: AppColors.ink)),
          const SizedBox(height: 4),
          Text(
              !canChange
                  ? 'You sign in with Google or Apple, so your email is managed there.'
                  : pending != null
                      ? 'Waiting for you to open the link we sent to $pending.'
                      : "You sign in with this. Other members can't see it.",
              style: AppText.bodySmall),
        ]),
      ),
      if (canChange) TextButton(onPressed: _changeEmail, child: const Text('Change')),
    ]);
  }

  Widget _field(String label, TextEditingController controller,
          {required String hint,
          String? note,
          int? max,
          int lines = 1,
          TextInputType? keyboard,
          TextCapitalization capitals = TextCapitalization.none,
          String? autofill}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: AppFonts.sans(size: 12, weight: FontWeight.w500, color: AppColors.ink3)),
          const SizedBox(height: 6),
          TextField(
            key: Key('edit_$label'),
            controller: controller,
            keyboardType: keyboard ?? (lines > 1 ? TextInputType.multiline : null),
            textCapitalization: capitals,
            autofillHints: autofill == null ? null : [autofill],
            minLines: 1,
            maxLines: lines,
            maxLength: max,
            // A bio is one paragraph; the server would join the lines anyway.
            inputFormatters: [FilteringTextInputFormatter.deny('\n', replacementString: ' ')],
            onChanged: (_) => setState(() => _error = null),
            style: AppFonts.sans(size: 15, color: AppColors.ink),
            decoration: InputDecoration(hintText: hint, helperText: note, helperMaxLines: 3),
          ),
        ]),
      );
}

/// Asks for the new address and sends the link. Pops the address once it is sent.
class _EmailDialog extends StatefulWidget {
  const _EmailDialog({required this.current, required this.send});
  final String current;
  final Future<void> Function(String email) send;

  @override
  State<_EmailDialog> createState() => _EmailDialogState();
}

class _EmailDialogState extends State<_EmailDialog> {
  final _email = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final email = _email.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    if (email.toLowerCase() == widget.current.toLowerCase()) {
      setState(() => _error = 'That is already your email.');
      return;
    }
    setState(() => (_busy = true, _error = null));
    try {
      await widget.send(email);
      if (mounted) Navigator.of(context).pop(email);
    } catch (e) {
      if (mounted) setState(() => (_busy = false, _error = _EditProfileScreenState._text(e)));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Change your email'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                "We'll send a link to the new address. If you also get one at your current address, open both. "
                'Until then you keep signing in with ${widget.current}.',
                style: AppText.body),
            const SizedBox(height: AppSpacing.md),
            TextField(
              key: const Key('new_email'),
              controller: _email,
              autofocus: true,
              autocorrect: false,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              onSubmitted: (_) => _busy ? null : _send(),
              style: AppFonts.sans(size: 15, color: AppColors.ink),
              decoration: InputDecoration(hintText: 'New email address', errorText: _error, errorMaxLines: 3),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: _busy ? null : _send, child: Text(_busy ? 'Sending' : 'Send link')),
        ],
      );
}
