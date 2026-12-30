import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:share_plus/share_plus.dart';

import '../core/theme.dart';
import '../services/auth_service.dart';
import '../services/churn_telemetry_service.dart';
import '../services/friend_chat_service.dart';
import 'screenshot_send_sheet.dart';

/// The app's own picture of the screen, ready to send.
class ScreenPicture {
  const ScreenPicture(this.bytes, {this.extension = 'png', this.isPrivateChat = false});
  final Uint8List bytes;
  final String extension;

  /// Taken inside a friend's or a group's chat, so it can show what others wrote.
  final bool isPrivateChat;
}

/// Offers to share the screen when someone takes a screenshot.
///
/// Android 14+ and iPhones only say that a screenshot was taken; neither hands
/// over the picture, and reading it from the gallery needs a photo permission
/// that Google Play restricts. So the app draws the same screen again, without
/// the status bar. Older Android has no such signal, and nothing appears there.
///
/// Nothing leaves the phone until the person picks where it goes.
class ScreenshotShare extends StatefulWidget {
  const ScreenshotShare({super.key, required this.enabled, required this.child});

  /// Only inside the signed-in app: never over sign-in, password or guest screens.
  final bool enabled;
  final Widget child;

  /// How many charts are alive. A chart is a web page, which Flutter cannot
  /// draw into a picture, so the phone copies the screen instead.
  static int openCharts = 0;

  static const autoHide = Duration(seconds: 8);

  @override
  State<ScreenshotShare> createState() => _ScreenshotShareState();
}

class _ScreenshotShareState extends State<ScreenshotShare> {
  static const _phone = MethodChannel('tt/screen_capture');
  static const _maxSide = 2400.0;

  final _screen = GlobalKey();
  ScreenPicture? _picture;
  Timer? _hide;
  bool _capturing = false;
  bool _choosing = false;

  @override
  void initState() {
    super.initState();
    ChurnTelemetryService.instance.onScreenshot = _onScreenshot;
  }

  @override
  void didUpdateWidget(ScreenshotShare old) {
    super.didUpdateWidget(old);
    if (!widget.enabled) {
      _hide?.cancel();
      _picture = null;
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
    if (ChurnTelemetryService.instance.onScreenshot == _onScreenshot) {
      ChurnTelemetryService.instance.onScreenshot = null;
    }
    super.dispose();
  }

  Future<void> _onScreenshot() async {
    // Several quick screenshots keep one popup, with the newest picture.
    if (!widget.enabled || _capturing || _choosing) return;
    _capturing = true;
    try {
      if (_picture != null) {
        // The phone's copy would include the popup itself.
        _close();
        await WidgetsBinding.instance.endOfFrame;
        if (ScreenshotShare.openCharts > 0) await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final isPrivateChat = FriendChatService.openChatId != null;
      final picture = await _capture(isPrivateChat);
      if (!mounted || !widget.enabled || picture == null) return;
      setState(() => _picture = picture);
      _hide?.cancel();
      // Someone using a screen reader needs longer than a timer allows.
      if (!MediaQuery.accessibleNavigationOf(context)) _hide = Timer(ScreenshotShare.autoHide, _close);
    } catch (e) {
      debugPrint('ScreenshotShare: could not draw the screen: $e');
    } finally {
      _capturing = false;
    }
  }

  Future<ScreenPicture?> _capture(bool isPrivateChat) async {
    final png = await _fromPhone() ?? await _fromFlutter();
    if (png == null) return null;
    // Chats take up to 5 MB; a busy screen as a PNG can get near it.
    if (png.length < 1500 * 1024) return ScreenPicture(png, isPrivateChat: isPrivateChat);
    return ScreenPicture(await compute(_toJpeg, png), extension: 'jpg', isPrivateChat: isPrivateChat);
  }

  Future<Uint8List?> _fromPhone() async {
    if (ScreenshotShare.openCharts <= 0) return null;
    try {
      return await _phone.invokeMethod<Uint8List>('capture').timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('ScreenshotShare: the phone could not copy the screen: $e');
      return null;
    }
  }

  Future<Uint8List?> _fromFlutter() async {
    final box = _screen.currentContext?.findRenderObject();
    if (box is! RenderRepaintBoundary) return null;
    final ratio = math.min(MediaQuery.devicePixelRatioOf(context), _maxSide / box.size.longestSide);
    final image = await box.toImage(pixelRatio: ratio);
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.png))?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  void _close() {
    _hide?.cancel();
    if (mounted && _picture != null) setState(() => _picture = null);
  }

  Future<void> _toChats() async {
    final picture = _picture;
    final nav = AuthService.navigatorKey.currentContext;
    if (picture == null || nav == null) return;
    ChurnTelemetryService.instance.recordButtonTap('screenshot_share_chats');
    _close();
    _choosing = true;
    try {
      await showScreenshotSendSheet(nav, picture);
    } finally {
      _choosing = false;
    }
  }

  Future<void> _toApps(Rect? from) async {
    final picture = _picture;
    if (picture == null) return;
    ChurnTelemetryService.instance.recordButtonTap('screenshot_share_apps');
    _close();
    try {
      await SharePlus.instance.share(ShareParams(
        files: [XFile.fromData(picture.bytes, mimeType: picture.extension == 'png' ? 'image/png' : 'image/jpeg')],
        fileNameOverrides: ['trading-titans.${picture.extension}'],
        sharePositionOrigin: from,
      ));
    } catch (e) {
      debugPrint('ScreenshotShare: sharing failed: $e');
      final nav = AuthService.navigatorKey.currentContext;
      if (nav == null || !nav.mounted) return;
      ScaffoldMessenger.maybeOf(nav)
          ?.showSnackBar(const SnackBar(content: Text('That could not be shared. Please try again.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return widget.child;
    final picture = _picture;
    return Stack(fit: StackFit.passthrough, children: [
      RepaintBoundary(key: _screen, child: widget.child),
      // At the top, because phones show their own screenshot preview at the bottom.
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 220),
          reverseDuration: Duration.zero,
          transitionBuilder: (child, a) => SlideTransition(
              position: Tween(begin: const Offset(0, -1), end: Offset.zero)
                  .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
              child: child),
          child: picture == null
              ? const SizedBox.shrink()
              : _Popup(key: ObjectKey(picture), picture: picture, onChats: _toChats, onApps: _toApps, onClose: _close),
        ),
      ),
    ]);
  }
}

Uint8List _toJpeg(Uint8List png) => img.encodeJpg(img.decodePng(png)!, quality: 88);

/// Sits above the Navigator, so nothing here may need an Overlay (no tooltips).
class _Popup extends StatelessWidget {
  const _Popup({super.key, required this.picture, required this.onChats, required this.onApps, required this.onClose});
  final ScreenPicture picture;
  final VoidCallback onChats;
  final void Function(Rect? from) onApps;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => SafeArea(
        bottom: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: GestureDetector(
              onVerticalDragEnd: (d) {
                if ((d.primaryVelocity ?? 0) < 0) onClose();
              },
              child: Container(
                margin: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.xl),
                  boxShadow: const [BoxShadow(color: Color(0x40000000), offset: Offset(0, 6), blurRadius: 20)],
                ),
                child: Material(
                  color: AppColors.pureWhite,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.xl), side: BorderSide(color: AppColors.birch)),
                  clipBehavior: Clip.antiAlias,
                  child: Semantics(
                    container: true,
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ScreenPictureThumb(picture, width: 56, height: 100),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Expanded(child: Text('Share this screenshot?', style: AppText.cardTitle)),
                              InkResponse(
                                onTap: onClose,
                                radius: 22,
                                child: Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: Icon(Icons.close_rounded, size: 20, color: AppColors.ink3, semanticLabel: 'Close'),
                                ),
                              ),
                            ]),
                            Text(
                              picture.isPrivateChat
                                  ? 'It shows a private chat. Ask before you share it.'
                                  : 'Send it to a Titans chat or another app.',
                              style: AppText.bodySmall,
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.xs, children: [
                              FilledButton.icon(
                                style: _compact,
                                onPressed: onChats,
                                icon: const Icon(Icons.forum_outlined, size: 18),
                                label: const Text('Titans chat'),
                              ),
                              Builder(
                                builder: (button) => OutlinedButton.icon(
                                  style: _compact,
                                  onPressed: () {
                                    final box = button.findRenderObject() as RenderBox?;
                                    onApps(box == null ? null : box.localToGlobal(Offset.zero) & box.size);
                                  },
                                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                                  label: const Text('Other apps'),
                                ),
                              ),
                            ]),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  static final _compact = ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
    textStyle: WidgetStatePropertyAll(AppFonts.sans(size: 13, weight: FontWeight.w600)),
  );
}

/// A small copy of the picture, cut from the top.
class ScreenPictureThumb extends StatelessWidget {
  const ScreenPictureThumb(this.picture, {super.key, required this.width, required this.height});
  final ScreenPicture picture;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.sm), border: Border.all(color: AppColors.birch)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Image.memory(picture.bytes,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              cacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).round(),
              semanticLabel: 'Your screenshot'),
        ),
      );
}
