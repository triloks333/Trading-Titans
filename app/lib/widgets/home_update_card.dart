import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../services/app_update_service.dart';
import '../services/auth_service.dart';
import '../services/churn_telemetry_service.dart';
import 'update_dialogs.dart';

/// The optional update on Home: a slim bar with one button. It never blocks
/// anything, and takes no space when there is no update.
///
/// It sits above Home's list rather than in it: the restart must only happen
/// while the user is looking at Home, and a list drops rows scrolled off screen.
class HomeUpdateCard extends StatefulWidget {
  const HomeUpdateCard({super.key, this.service});

  /// Replaces [AppUpdateService.instance] (tests).
  final AppUpdateService? service;

  @override
  State<HomeUpdateCard> createState() => _HomeUpdateCardState();
}

class _HomeUpdateCardState extends State<HomeUpdateCard> with WidgetsBindingObserver {
  late final AppUpdateService _updates = widget.service ?? AppUpdateService.instance;
  Timer? _restart;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updates.check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _restart?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _updates.check();
    setState(() {}); // A download may have finished while the app was away.
  }

  /// Home is on top and the app is in front: nothing to interrupt.
  bool get _onHome {
    final app = WidgetsBinding.instance.lifecycleState;
    return mounted &&
        (app == null || app == AppLifecycleState.resumed) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
  }

  /// Leaves the "Restarting" line up for a moment, then installs if the user is
  /// still on Home. If not, the next build on Home schedules it again.
  void _scheduleRestart() {
    if (_restart?.isActive ?? false) return;
    _restart = Timer(const Duration(milliseconds: 1500), () {
      if (_onHome) _updates.install();
    });
  }

  Future<void> _update(String storeUrl) async {
    ChurnTelemetryService.instance.recordButtonTap('global_soft_update_now_btn');
    if (await _updates.start()) return;
    final opened = await openStore(storeUrl);
    if (!opened && mounted) showStoreError(context);
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    return ListenableBuilder(
      listenable: _updates,
      builder: (context, _) {
        final stage = _updates.stage;
        final offered = _updates.playHasUpdate ?? (auth.needsSoftUpdate && _storeFits(auth.updateUrl));
        if (stage == UpdateStage.idle && !offered) return const SizedBox.shrink();

        final restartingSoon = stage == UpdateStage.downloaded && _updates.restartWhenReady;
        if (restartingSoon && _onHome) _scheduleRestart();
        final version = auth.needsSoftUpdate && auth.latestVersion.isNotEmpty ? 'Version ${auth.latestVersion}' : 'A new version';

        final (title, detail) = switch (stage) {
          UpdateStage.idle || UpdateStage.starting => (
              '$version is ready',
              _updates.failed ? 'The update stopped. Please try again.' : 'Update when it suits you.',
            ),
          UpdateStage.downloading => ('Downloading the update', 'Keep using the app. It restarts from Home when done.'),
          UpdateStage.downloaded when !restartingSoon => (
              'Update downloaded',
              _updates.failed ? 'The app didn\'t restart. Please try again.' : 'Restart the app to finish.',
            ),
          UpdateStage.downloaded || UpdateStage.restarting => ('Update downloaded', 'Restarting the app…'),
        };

        return Semantics(
          container: true,
          liveRegion: true,
          child: Container(
            key: const Key('home_update_card'),
            decoration: BoxDecoration(
              color: AppColors.goldPale,
              border: Border(bottom: BorderSide(color: AppColors.goldBorder)),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 10, AppSpacing.lg, 10),
                child: Row(children: [
                  Icon(Icons.system_update_alt_rounded, size: 22, color: AppColors.goldMid),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: AppText.bodyBold),
                      Text(detail, style: AppText.bodySmall.copyWith(color: _updates.failed ? AppColors.bear : AppColors.ink3)),
                    ]),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  if (stage == UpdateStage.idle)
                    _button('Update', () => _update(auth.updateUrl))
                  else if (stage == UpdateStage.downloaded && !restartingSoon)
                    _button('Restart', _updates.install)
                  else if (stage != UpdateStage.downloading)
                    const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
                ]),
              ),
              if (stage == UpdateStage.downloading) const LinearProgressIndicator(minHeight: 2),
            ]),
          ),
        );
      },
    );
  }

  Widget _button(String label, VoidCallback onPressed) => FilledButton(
        key: const Key('home_update_btn'),
        onPressed: onPressed,
        style: FilledButton.styleFrom(minimumSize: const Size(64, 40), padding: const EdgeInsets.symmetric(horizontal: 18)),
        child: Text(label),
      );

  /// A browser has nothing to update, and an iPhone must never be sent to
  /// Google Play when only the Android version is configured.
  static bool _storeFits(String url) {
    if (kIsWeb) return false;
    return defaultTargetPlatform != TargetPlatform.iOS || url.contains('apps.apple.com');
  }
}
