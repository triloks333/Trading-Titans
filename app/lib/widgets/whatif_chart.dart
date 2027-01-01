import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/theme.dart';
import '../core/whatif_math.dart';

typedef WhatIfLine = ({String name, Color color, List<double> values, bool dashed});

/// The What-If growth chart. Dragging or tapping reads the value of every line
/// on that day; the legend shows the latest day otherwise.
class WhatIfChart extends StatefulWidget {
  const WhatIfChart({super.key, required this.days, required this.lines, required this.format, required this.semanticsLabel});

  final List<int> days;

  /// The first line is drawn on top, with a soft fill under it.
  final List<WhatIfLine> lines;
  final String Function(double) format;
  final String semanticsLabel;

  @override
  State<WhatIfChart> createState() => _WhatIfChartState();
}

class _WhatIfChartState extends State<WhatIfChart> {
  int? _at;

  /// The day nearest to [x], placed by date like the lines are.
  void _touch(double x, double width) {
    final days = widget.days;
    final day = days.first + (x / width).clamp(0.0, 1.0) * (days.last - days.first);
    var lo = 0, hi = days.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      days[mid] < day ? lo = mid + 1 : hi = mid;
    }
    if (lo > 0 && day - days[lo - 1] < days[lo] - day) lo--;
    if (lo != _at) setState(() => _at = lo);
  }

  void _clear() => setState(() => _at = null);

  @override
  void didUpdateWidget(WhatIfChart old) {
    super.didUpdateWidget(old);
    if (old.days.length != widget.days.length || old.days.first != widget.days.first) _at = null;
  }

  @override
  Widget build(BuildContext context) {
    final i = _at ?? widget.days.length - 1;
    final date = DateFormat(_at == null ? 'MMM yyyy' : 'd MMM yyyy');
    final small = AppFonts.mono(size: 11, color: AppColors.ink4);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 14, runSpacing: 4, children: [
        for (final l in widget.lines)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 3, decoration: BoxDecoration(color: l.color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 5),
            Text(l.name, style: AppFonts.sans(size: 12, color: AppColors.ink3)),
            const SizedBox(width: 5),
            Text(widget.format(l.values[i]), style: AppFonts.mono(size: 12, weight: FontWeight.w600, color: AppColors.ink)),
          ]),
      ]),
      const SizedBox(height: 10),
      Semantics(
        label: widget.semanticsLabel,
        child: LayoutBuilder(
          builder: (_, box) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _touch(d.localPosition.dx, box.maxWidth),
            onHorizontalDragStart: (d) => _touch(d.localPosition.dx, box.maxWidth),
            onHorizontalDragUpdate: (d) => _touch(d.localPosition.dx, box.maxWidth),
            onHorizontalDragEnd: (_) => _clear(),
            onHorizontalDragCancel: _clear,
            child: SizedBox(
              height: 150,
              child: CustomPaint(
                size: Size.infinite,
                painter: _ChartPainter(widget.days, widget.lines, _at, AppColors.birch, AppColors.pureWhite),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        Text(DateFormat('MMM yyyy').format(whatIfDate(widget.days.first)), style: small),
        Expanded(
          child: Text(
            _at == null ? 'Drag to look back' : date.format(whatIfDate(widget.days[i])),
            textAlign: TextAlign.center,
            style: _at == null ? AppFonts.sans(size: 11, color: AppColors.ink4) : small.copyWith(color: AppColors.ink),
          ),
        ),
        Text(DateFormat('MMM yyyy').format(whatIfDate(widget.days.last)), style: small),
      ]),
    ]);
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.days, this.lines, this.at, this.grid, this.surface);

  final List<int> days;
  final List<WhatIfLine> lines;
  final int? at;
  final Color grid, surface;

  @override
  void paint(Canvas canvas, Size size) {
    var lo = double.infinity, hi = double.negativeInfinity;
    for (final l in lines) {
      for (final v in l.values) {
        lo = math.min(lo, v);
        hi = math.max(hi, v);
      }
    }
    final span = hi > lo ? hi - lo : 1.0, first = days.first, width = math.max(1, days.last - first);
    Offset point(List<double> v, int i) =>
        Offset(size.width * (days[i] - first) / width, 5 + (size.height - 10) * (1 - (v[i] - lo) / span));

    final rule = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final f in const [0.0, 0.5, 1.0]) {
      final y = 5 + (size.height - 10) * f;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), rule);
    }

    // A phone is about 400 points wide: more days than that only cost time.
    final step = math.max(1, days.length ~/ 400);
    for (var n = lines.length - 1; n >= 0; n--) {
      final l = lines[n];
      final start = point(l.values, 0), path = Path()..moveTo(start.dx, start.dy);
      for (var i = step; i < days.length - 1; i += step) {
        final p = point(l.values, i);
        path.lineTo(p.dx, p.dy);
      }
      final end = point(l.values, days.length - 1);
      path.lineTo(end.dx, end.dy);
      if (n == 0) {
        final fill = Path.from(path)
          ..lineTo(size.width, size.height)
          ..lineTo(0, size.height)
          ..close();
        canvas.drawPath(
          fill,
          Paint()
            ..shader = ui.Gradient.linear(Offset.zero, Offset(0, size.height), [l.color.withValues(alpha: 0.22), l.color.withValues(alpha: 0)]),
        );
      }
      canvas.drawPath(
        l.dashed ? _dash(path) : path,
        Paint()
          ..color = l.color
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = n == 0 ? 2 : 1.4,
      );
    }

    final i = at;
    if (i == null) return;
    final x = point(lines.first.values, i).dx;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), Paint()..color = lines.first.color.withValues(alpha: 0.5));
    for (final l in lines) {
      final p = point(l.values, i);
      canvas.drawCircle(p, 5, Paint()..color = surface);
      canvas.drawCircle(p, 3.5, Paint()..color = l.color);
    }
  }

  static Path _dash(Path path) {
    final out = Path();
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 8) {
        out.addPath(m.extractPath(d, d + 4), Offset.zero);
      }
    }
    return out;
  }

  @override
  bool shouldRepaint(_ChartPainter old) => old.days != days || old.lines != lines || old.at != at || old.surface != surface;
}
