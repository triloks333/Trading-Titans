import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;

import '../../core/theme.dart';

/// Lets the member move and zoom a picture inside a circle, then returns it as a
/// 512 px square JPEG (or null if they go back).
///
/// Redrawing the picture also drops everything hidden in the original file,
/// including where it was taken, which must not reach a public photo.
class PhotoCropScreen extends StatefulWidget {
  const PhotoCropScreen({super.key, required this.bytes});

  final Uint8List bytes;

  static const int outputSize = 512;

  @override
  State<PhotoCropScreen> createState() => _PhotoCropScreenState();
}

class _PhotoCropScreenState extends State<PhotoCropScreen> {
  final _frame = GlobalKey();
  final _view = TransformationController();
  ui.Image? _image;
  bool _failed = false;
  bool _saving = false;
  double? _centredFor;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void dispose() {
    _view.dispose();
    _image?.dispose();
    super.dispose();
  }

  Future<void> _decode() async {
    try {
      final image = await decodeImageFromList(widget.bytes);
      if (!mounted) return image.dispose();
      setState(() => _image = image);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _done() async {
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    try {
      final frame = _frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final shot = await frame.toImage(pixelRatio: PhotoCropScreen.outputSize / frame.size.width);
      final pixels = (await shot.toByteData())!.buffer.asUint8List();
      final jpeg = await compute(_encode, (pixels, shot.width, shot.height));
      shot.dispose();
      if (mounted) nav.pop(jpeg);
    } catch (_) {
      if (mounted) setState(() => (_saving = false, _failed = true));
    }
  }

  static Uint8List _encode((Uint8List, int, int) shot) => img.encodeJpg(
        img.Image.fromBytes(width: shot.$2, height: shot.$3, bytes: shot.$1.buffer, numChannels: 4),
        quality: 85,
      );

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text('Position your photo', style: AppFonts.sans(size: 17, weight: FontWeight.w600, color: Colors.white)),
      ),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: Center(
              child: _failed
                  ? Padding(
                      padding: const EdgeInsets.all(AppSpacing.xl),
                      child: Text("That picture couldn't be opened. Go back and try another one.",
                          textAlign: TextAlign.center, style: AppFonts.sans(size: 14, color: Colors.white70)),
                    )
                  : image == null
                      ? const CircularProgressIndicator()
                      : Padding(padding: const EdgeInsets.all(AppSpacing.lg), child: _cropper(image)),
            ),
          ),
          Text('Drag to move, pinch to zoom', style: AppFonts.sans(size: 13, color: Colors.white70)),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: image == null || _failed || _saving ? null : _done,
                child: Text(_saving ? 'Saving…' : 'Use this photo'),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _cropper(ui.Image image) => AspectRatio(
        aspectRatio: 1,
        child: LayoutBuilder(builder: (context, box) {
          final side = box.maxWidth;
          // Scaled so the shorter edge fills the frame: no empty bars at any position.
          final scale = side / (image.width < image.height ? image.width : image.height);
          final w = image.width * scale, h = image.height * scale;
          if (_centredFor != side) {
            _centredFor = side;
            _view.value = Matrix4.translationValues((side - w) / 2, (side - h) / 2, 0);
          }
          return Stack(children: [
            RepaintBoundary(
              key: _frame,
              child: ColoredBox(
                color: Colors.white,
                child: InteractiveViewer(
                  transformationController: _view,
                  constrained: false,
                  minScale: 1,
                  maxScale: 5,
                  child: SizedBox(width: w, height: h, child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium)),
                ),
              ),
            ),
            const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _CircleGuide()))),
          ]);
        }),
      );
}

/// Dims what the round photo will hide.
class _CircleGuide extends CustomPainter {
  const _CircleGuide();

  @override
  void paint(Canvas canvas, Size size) {
    final circle = Rect.fromLTWH(0, 0, size.width, size.height).deflate(1);
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addOval(circle),
      Paint()..color = Colors.black.withValues(alpha: 0.6),
    );
    canvas.drawOval(
      circle,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(_CircleGuide oldDelegate) => false;
}
