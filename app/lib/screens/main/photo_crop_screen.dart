import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;

import '../../core/theme.dart';

/// Lets the member move and zoom a picture inside a circle, then returns it as a
/// 512 px square JPEG (or null if they go back).
///
/// It opens with the picture filling the circle. Zooming out goes as far as the
/// whole picture fitting inside it, with a blurred copy behind to fill the gaps.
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
  ui.Image? _image;
  bool _failed = false;
  bool _saving = false;

  /// 1 fills the frame along the picture's shorter edge.
  double _zoom = 1;
  static const _maxZoom = 5.0;

  /// The picture's centre, away from the middle of the frame, in frame widths.
  Offset _centre = Offset.zero;
  double _zoomAtStart = 1;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void dispose() {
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

  /// The picture's size at zoom 1, in frame widths.
  Size get _fill {
    final short = math.min(_image!.width, _image!.height);
    return Size(_image!.width / short, _image!.height / short);
  }

  /// Small enough for the picture's corners to touch the circle.
  double get _minZoom => 1 / math.sqrt(_fill.width * _fill.width + _fill.height * _fill.height);

  /// Zooms to [zoom] around [focal] and moves by [by], both in frame widths from
  /// the middle. A picture bigger than the frame always covers it; a smaller one
  /// always stays inside it.
  void _place(double zoom, {Offset focal = Offset.zero, Offset by = Offset.zero}) {
    final next = zoom.clamp(_minZoom, _maxZoom);
    final moved = focal + (_centre - focal) * (next / _zoom) + by;
    final spareX = (_fill.width * next - 1).abs() / 2, spareY = (_fill.height * next - 1).abs() / 2;
    setState(() {
      _zoom = next;
      _centre = Offset(moved.dx.clamp(-spareX, spareX), moved.dy.clamp(-spareY, spareY));
    });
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
          if (image != null && !_failed) _zoomBar(),
          Text('Drag to move, pinch to zoom in or out', style: AppFonts.sans(size: 13, color: Colors.white70)),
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

  /// Steps evenly from the whole picture to the closest zoom.
  Widget _zoomBar() {
    final low = math.log(_minZoom), high = math.log(_maxZoom);
    Widget button(IconData icon, String label, double factor) => IconButton(
          tooltip: label,
          color: Colors.white,
          disabledColor: Colors.white30,
          onPressed: (factor < 1 ? _zoom <= _minZoom : _zoom >= _maxZoom) ? null : () => _place(_zoom * factor),
          icon: Icon(icon),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      child: Row(children: [
        button(Icons.zoom_out_rounded, 'Zoom out', 1 / 1.25),
        Expanded(
          child: Slider(
            min: low,
            max: high,
            value: math.log(_zoom).clamp(low, high),
            semanticFormatterCallback: (v) => '${(math.exp(v) * 100).round()}%',
            onChanged: (v) => _place(math.exp(v)),
          ),
        ),
        button(Icons.zoom_in_rounded, 'Zoom in', 1.25),
      ]),
    );
  }

  Widget _cropper(ui.Image image) => AspectRatio(
        aspectRatio: 1,
        child: LayoutBuilder(builder: (context, box) {
          final side = box.maxWidth;
          final w = _fill.width * _zoom * side, h = _fill.height * _zoom * side;
          Offset fromMiddle(Offset p) => Offset(p.dx / side - 0.5, p.dy / side - 0.5);
          return GestureDetector(
            key: const Key('photo_crop_area'),
            onScaleStart: (_) => _zoomAtStart = _zoom,
            onScaleUpdate: (d) =>
                _place(_zoomAtStart * d.scale, focal: fromMiddle(d.localFocalPoint), by: d.focalPointDelta / side),
            child: Stack(children: [
              RepaintBoundary(
                key: _frame,
                child: ClipRect(
                  child: ColoredBox(
                    color: Colors.black,
                    child: Stack(fit: StackFit.expand, children: [
                      if (w < side || h < side)
                        ImageFiltered(
                          imageFilter: ui.ImageFilter.blur(sigmaX: side / 16, sigmaY: side / 16, tileMode: TileMode.clamp),
                          child: RawImage(image: image, fit: BoxFit.cover),
                        ),
                      Positioned(
                        left: side / 2 + _centre.dx * side - w / 2,
                        top: side / 2 + _centre.dy * side - h / 2,
                        width: w,
                        height: h,
                        child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                      ),
                    ]),
                  ),
                ),
              ),
              const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _CircleGuide()))),
            ]),
          );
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
