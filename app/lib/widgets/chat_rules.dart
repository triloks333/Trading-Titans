import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme.dart';

/// The rules of Titans Room, one-to-one chats and groups.
///
/// The server refuses abusive words itself (`chat_has_blocked_word`), whatever
/// this phone agreed to.
class ChatRules {
  const ChatRules._();

  static const _agreedKey = 'chat_rules_agreed_v1';

  static const List<(IconData, String, String)> rules = [
    (Icons.handshake_outlined, 'Be respectful', 'No insults, threats, bullying or harassment.'),
    (
      Icons.block_rounded,
      'No abusive or offensive words',
      'In any language. A message with one is not sent, even if the word is disguised.'
    ),
    (
      Icons.diversity_3_outlined,
      'No hate',
      'Nothing against anyone\'s religion, caste, gender, region, disability or community.'
    ),
    (Icons.no_adult_content_rounded, 'Nothing sexual or violent', 'This covers photos and voice messages too.'),
    (
      Icons.gpp_bad_outlined,
      'No scams or paid tips',
      'Don\'t sell tips, promise returns, or ask for money, OTPs or passwords.'
    ),
    (Icons.lock_outline_rounded, 'Respect privacy', 'Don\'t share someone else\'s number, photos or chats.'),
  ];

  static const consequence =
      'Hold a message to report it. Our team can remove it and pause the sender. Repeated or serious abuse can close an account.';

  /// Shows the rules once, before the first message. True when they are agreed to.
  static Future<bool> agree(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_agreedKey) == true) return true;
    if (!context.mounted) return false;
    final yes = await _open(context, ask: true) == true;
    if (yes) await prefs.setBool(_agreedKey, true);
    return yes;
  }

  static Future<void> show(BuildContext context) => _open(context, ask: false);

  static Future<bool?> _open(BuildContext context, {required bool ask}) => showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheet) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                  children: [
                    Text('Chat rules', style: AppFonts.sans(size: 20, weight: FontWeight.w700, color: AppColors.ink)),
                    const SizedBox(height: 2),
                    Text('For Titans Room, your chats and groups.', style: AppText.body),
                    const SizedBox(height: AppSpacing.md),
                    for (final (icon, title, detail) in rules)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Icon(icon, size: 22, color: AppColors.goldMid),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(title, style: AppText.bodyBold),
                              Text(detail, style: AppText.bodySmall),
                            ]),
                          ),
                        ]),
                      ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(consequence, style: AppText.bodySmall),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(sheet, true),
                    child: Text(ask ? 'I agree' : 'Done'),
                  ),
                ),
              ),
            ]),
          ),
        ),
      );
}
