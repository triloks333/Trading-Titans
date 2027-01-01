import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_update/in_app_update.dart';

/// Google Play's in-app update calls, behind an interface so tests can fake them.
class PlayUpdates {
  const PlayUpdates();
  Future<AppUpdateInfo> check() => InAppUpdate.checkForUpdate();

  /// Shows Play's own confirmation, then downloads. Never completes when the
  /// download is cancelled later, so [states] is the source of truth.
  Future<AppUpdateResult> startDownload() => InAppUpdate.startFlexibleUpdate();
  Stream<InstallStatus> get states => InAppUpdate.installUpdateListener;

  /// Closes the app, installs and reopens it. The plugin's future never
  /// completes, so callers must not wait on it.
  Future<void> install() => InAppUpdate.completeFlexibleUpdate();
}

enum UpdateStage { idle, starting, downloading, downloaded, restarting }

/// The optional update offered on Home. On Android, Google Play says whether
/// there is one, downloads it while the app stays usable, and installs it.
class AppUpdateService extends ChangeNotifier {
  AppUpdateService({this.play = const PlayUpdates(), bool? supported})
      : _supported = supported ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static final instance = AppUpdateService();

  final PlayUpdates play;
  final bool _supported;

  /// Play's answer. Null when it can't say: iOS, web, a sideloaded build or no
  /// Play Store. The `app_config` version decides then.
  bool? get playHasUpdate => _playHasUpdate;
  bool? _playHasUpdate;

  UpdateStage get stage => _stage;
  UpdateStage _stage = UpdateStage.idle;

  /// True when the last attempt stopped for a reason other than the user's no.
  bool get failed => _failed;
  bool _failed = false;

  /// True when the download finished while the user was here waiting for it.
  /// A download left over from an earlier session waits for a tap instead, so
  /// the app does not close on someone who has just opened it.
  bool get restartWhenReady => _restartWhenReady;
  bool _restartWhenReady = false;

  StreamSubscription<InstallStatus>? _states;
  Timer? _installTimeout;
  DateTime? _lastCheck;

  void _set(UpdateStage stage, {bool failed = false}) {
    _stage = stage;
    _failed = failed;
    notifyListeners();
  }

  /// Asks Play, at most once an hour.
  Future<void> check() async {
    final last = _lastCheck;
    if (!_supported || _stage != UpdateStage.idle) return;
    if (last != null && DateTime.now().difference(last) < const Duration(hours: 1)) return;
    _lastCheck = DateTime.now();
    try {
      final info = await play.check();
      if (_stage != UpdateStage.idle) return;
      _apply(info);
    } catch (_) {
      _lastCheck = null; // Offline, most likely. Ask again next time.
    }
  }

  void _apply(AppUpdateInfo info) {
    final inProgress = info.updateAvailability == UpdateAvailability.developerTriggeredUpdateInProgress;
    _playHasUpdate = inProgress ||
        info.updateAvailability == UpdateAvailability.updateAvailable ||
        info.installStatus == InstallStatus.downloaded;
    _set(info.installStatus == InstallStatus.downloaded ? UpdateStage.downloaded : UpdateStage.idle);
  }

  /// Starts the download. False when Play can't do it here, so the caller
  /// should open the store page instead.
  Future<bool> start() async {
    if (!_supported) return false;
    if (_stage != UpdateStage.idle) return true;
    _set(UpdateStage.starting);
    try {
      // Play accepts each answer once, so a retry needs a fresh one.
      final info = await play.check();
      _apply(info);
      if (_stage == UpdateStage.downloaded) return true;
      if (_playHasUpdate != true || !info.flexibleUpdateAllowed) return false;
    } catch (_) {
      _set(UpdateStage.idle);
      return false;
    }

    _set(UpdateStage.starting);
    _states ??= play.states.listen(_onState, onError: (_) {});
    unawaited(play.startDownload().then((result) {
      switch (result) {
        case AppUpdateResult.success:
          _onState(InstallStatus.downloaded);
        case AppUpdateResult.userDeniedUpdate:
          _set(UpdateStage.idle);
        case AppUpdateResult.inAppUpdateFailed:
          _set(UpdateStage.idle, failed: true);
      }
    }).catchError((Object _) {
      _set(UpdateStage.idle, failed: true);
    }));
    return true;
  }

  void _onState(InstallStatus status) {
    switch (status) {
      case InstallStatus.pending || InstallStatus.downloading:
        if (_stage == UpdateStage.starting) _set(UpdateStage.downloading);
      case InstallStatus.downloaded:
        if (_stage != UpdateStage.starting && _stage != UpdateStage.downloading) return;
        _restartWhenReady = true;
        _set(UpdateStage.downloaded);
      case InstallStatus.canceled:
        _set(UpdateStage.idle);
      case InstallStatus.failed:
        _set(UpdateStage.idle, failed: true);
      default:
        break;
    }
  }

  /// Installs the finished download. Play closes the app and opens the new one.
  void install() {
    if (_stage != UpdateStage.downloaded) return;
    _restartWhenReady = false;
    _set(UpdateStage.restarting);
    unawaited(play.install().catchError((Object _) => _set(UpdateStage.downloaded, failed: true)));
    // Still here after this long means it did not restart; offer it again.
    _installTimeout = Timer(const Duration(seconds: 30), () {
      if (_stage == UpdateStage.restarting) _set(UpdateStage.downloaded, failed: true);
    });
  }

  @override
  void dispose() {
    _states?.cancel();
    _installTimeout?.cancel();
    super.dispose();
  }
}
