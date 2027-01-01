import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/theme.dart';

/// Drag a message to the right and let go to answer it, as in WhatsApp.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply({super.key, required this.child, required this.onReply});

  final Widget child;

  /// Null leaves the message still.
  final VoidCallback? onReply;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> with SingleTickerProviderStateMixin {
  static const double _trigger = 56, _limit = 80;
  late final AnimationController _drag;

  // Not lazily: a message that cannot be answered never reads it before dispose.
  @override
  void initState() {
    super.initState();
    _drag = AnimationController.unbounded(vsync: this, value: 0);
  }

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails d) {
    final before = _drag.value;
    final now = (before + d.delta.dx).clamp(0.0, _limit);
    _drag.value = now;
    if (before < _trigger && now >= _trigger) HapticFeedback.lightImpact();
  }

  void _release() {
    if (_drag.value >= _trigger) widget.onReply?.call();
    _drag.animateTo(0, duration: const Duration(milliseconds: 160), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onReply == null) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: (_) => _release(),
      onHorizontalDragCancel: _release,
      child: AnimatedBuilder(
        animation: _drag,
        child: widget.child,
        builder: (_, child) => Stack(alignment: Alignment.centerLeft, children: [
          if (_drag.value > 4)
            Opacity(
              opacity: (_drag.value / _trigger).clamp(0.0, 1.0),
              child: Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Icon(Icons.reply_rounded, size: 22, color: AppColors.goldMid),
              ),
            ),
          Transform.translate(offset: Offset(_drag.value, 0), child: child),
        ]),
      ),
    );
  }
}
