import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/whats_new.dart';
import '../services/churn_telemetry_service.dart';
import 'auth_kit.dart';

Future<void> showWhatsNew(BuildContext context, WhatsNewContent content) =>
    showDialog<void>(context: context, builder: (_) => WhatsNewDialog(content));

/// Shown once, on the first open after an update.
class WhatsNewDialog extends StatelessWidget {
  const WhatsNewDialog(this.content, {super.key});
  final WhatsNewContent content;

  @override
  Widget build(BuildContext context) {
    final r = content.release;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.xl),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.sm, AppSpacing.xs),
            child: Row(children: [
              Expanded(child: Text('What\'s new', style: AppText.cardTitle)),
              IconButton(
                key: const Key('whats_new_close'),
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  ChurnTelemetryService.instance.recordButtonTap('whats_new_close_btn');
                  Navigator.of(context).pop();
                },
              ),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.lg),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _picture(context, r),
                const SizedBox(height: AppSpacing.lg),
                Text(r.headline, style: AppFonts.sans(size: 20, weight: FontWeight.w700, color: AppColors.ink, height: 1.25)),
                const SizedBox(height: AppSpacing.sm),
                _versionLine(r),
                const SizedBox(height: AppSpacing.md),
                Text(r.summary, style: AppFonts.sans(size: 14.5, color: AppColors.ink2, height: 1.5)),
                ..._section('Improved', r.improved),
                ..._section('Fixed', r.fixed),
                if (content.earlier.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  const Divider(),
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: const Key('whats_new_earlier'),
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: EdgeInsets.zero,
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      iconColor: AppColors.ink3,
                      collapsedIconColor: AppColors.ink3,
                      title: Text(
                        content.sinceLastUpdate ? 'Also since your last update' : 'Earlier updates',
                        style: AppFonts.sans(size: 14, weight: FontWeight.w600, color: AppColors.ink2),
                      ),
                      children: [
                        for (final e in content.earlier) ...[
                          _versionLine(e),
                          for (final line in [...e.improved, ...e.fixed]) _bullet(line),
                          const SizedBox(height: AppSpacing.md),
                        ],
                      ],
                    ),
                  ),
                ],
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _picture(BuildContext context, WhatsNewRelease r) => ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(fit: StackFit.expand, children: [
            r.image == null
                ? _panel()
                : Image.asset(r.image!, fit: BoxFit.cover, excludeFromSemantics: true, errorBuilder: (_, _, _) => _panel()),
            // The clip fades in over the picture once it is ready. People who turn
            // animations off, or whose phone can't open it, keep the picture.
            if (r.clip != null && !MediaQuery.disableAnimationsOf(context))
              Image.asset(
                r.clip!,
                key: const Key('whats_new_clip'),
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                frameBuilder: (_, child, frame, _) => AnimatedOpacity(
                  opacity: frame == null ? 0 : 1,
                  duration: const Duration(milliseconds: 250),
                  child: child,
                ),
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
          ]),
        ),
      );

  Widget _panel() => ColoredBox(
        color: AppColors.goldPale,
        child: const Center(child: TitanCrown(size: 72)),
      );

  Widget _versionLine(WhatsNewRelease r) => Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: AppCard.badge(AppColors.goldPale),
          child: Text('v${r.version}', style: AppFonts.mono(size: 12, weight: FontWeight.w600, color: AppColors.goldMid)),
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(child: Text(r.date, style: AppFonts.sans(size: 13, color: AppColors.ink4))),
      ]);

  List<Widget> _section(String title, List<String> lines) => [
        if (lines.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          Text(title, style: AppText.bodyBold),
          for (final line in lines) _bullet(line),
        ],
      ];

  Widget _bullet(String text) => Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 4, right: 10),
            child: Container(width: 5, height: 5, decoration: BoxDecoration(color: AppColors.ink4, shape: BoxShape.circle)),
          ),
          Expanded(child: Text(text, style: AppFonts.sans(size: 14, color: AppColors.ink2, height: 1.45))),
        ]),
      );
}
