import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Keeps dense image-grid loading feedback in paint, not widget rebuilds.
class ImageLoadingIndicator extends StatefulWidget {
  const ImageLoadingIndicator({
    super.key,
    required this.color,
    this.strokeWidth = 1.5,
  });

  final Color color;
  final double strokeWidth;

  @override
  State<ImageLoadingIndicator> createState() => _ImageLoadingIndicatorState();
}

class _ImageLoadingIndicatorState extends State<ImageLoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1333 * 2222),
  )..repeat();

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    child: SizedBox.square(
      dimension: 36,
      child: CustomPaint(
        painter: _LoadingArc(_animation, widget.color, widget.strokeWidth),
      ),
    ),
  );
}

class _LoadingArc extends CustomPainter {
  _LoadingArc(this.animation, this.color, this.strokeWidth)
    : super(repaint: animation);

  final Animation<double> animation;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final cycle = (animation.value * 2222) % 1;
    final head = const Interval(
      0,
      0.5,
      curve: Curves.fastOutSlowIn,
    ).transform(cycle);
    final tail = const Interval(
      0.5,
      1,
      curve: Curves.fastOutSlowIn,
    ).transform(cycle);
    final rotation = (animation.value * 1333) % 1;
    final start =
        -math.pi / 2 +
        tail * 1.5 * math.pi +
        rotation * 2 * math.pi +
        cycle * 0.5 * math.pi;
    final sweep = math.max((head - tail) * 1.5 * math.pi, 0.001);
    canvas.drawArc(
      (Offset.zero & size).deflate(strokeWidth / 2),
      start,
      sweep,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth,
    );
  }

  @override
  bool shouldRepaint(covariant _LoadingArc oldDelegate) =>
      oldDelegate.animation != animation ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}
