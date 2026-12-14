import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../data/net_worth_projection.dart';

const netWorthProjectionColor = Color(0xFFF1C878);
const netWorthChartHeight = 96.0;

/// Geometry in scroll-content coordinates, shared by painting, labels and
/// hit testing. Every three-month projection spans three monthly intervals.
class NetWorthTimeline {
  NetWorthTimeline({
    required this.viewportWidth,
    required List<int> amounts,
    required int actualCount,
    required this.labelWidths,
  }) {
    final lastActual = actualCount - 1;
    final projectedCount = amounts.length - actualCount;
    final span = lastActual + projectedCount * netWorthProjectionStepMonths;
    final widestActual = labelWidths.take(actualCount).reduce(math.max);
    final padding = labelWidths.reduce(math.max) / 2 + 6;
    final visibleMonths = projectedCount == 0 ? math.max(1, span) : 7;
    final monthWidth = math.max(
      widestActual + 12,
      (viewportWidth - padding * 2) / visibleMonths,
    );
    contentWidth = math.max(viewportWidth, padding * 2 + span * monthWidth);
    final min = amounts.reduce(math.min);
    final max = amounts.reduce(math.max);
    points = [
      for (final (i, amount) in amounts.indexed)
        Offset(
          span == 0
              ? viewportWidth / 2
              : padding +
                    monthWidth *
                        (i <= lastActual
                            ? i
                            : lastActual +
                                  (i - lastActual) *
                                      netWorthProjectionStepMonths),
          netWorthChartHeight *
              (max == min ? .5 : .05 + .9 * (max - amount) / (max - min)),
        ),
    ];
    // Open on the actual-to-projected transition. Leave the first estimate
    // inside the viewport with enough space for its whole label.
    initialOffset = projectedCount == 0
        ? contentWidth - viewportWidth
        : (points[actualCount].dx + padding - viewportWidth).clamp(
            0.0,
            contentWidth - viewportWidth,
          );
  }

  final double viewportWidth;
  final List<double> labelWidths;
  late final double contentWidth;
  late final double initialOffset;
  late final List<Offset> points;

  int nearest(double x) {
    for (var i = 1; i < points.length; i++) {
      if (x < (points[i - 1].dx + points[i].dx) / 2) return i - 1;
    }
    return points.length - 1;
  }
}

class NetWorthPainter extends CustomPainter {
  const NetWorthPainter({
    required this.points,
    required this.actualCount,
    this.selected,
  });

  final List<Offset> points;
  final int actualCount;
  final int? selected;

  @override
  void paint(Canvas canvas, Size size) {
    final history = Path()
      ..addPolygon(points.take(actualCount).toList(), false);
    final fill = Path.from(history)
      ..lineTo(points[actualCount - 1].dx, size.height)
      ..lineTo(points.first.dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()..color = AppColors.greenSoft.withValues(alpha: .13),
    );
    canvas.drawPath(history, _line(AppColors.greenSoft));

    if (actualCount < points.length) {
      final projection = Path()
        ..addPolygon(points.skip(actualCount - 1).toList(), false);
      final paint = _line(netWorthProjectionColor);
      for (final metric in projection.computeMetrics()) {
        for (var start = 0.0; start < metric.length; start += 9) {
          canvas.drawPath(
            metric.extractPath(start, math.min(start + 5, metric.length)),
            paint,
          );
        }
      }
      for (final point in points.skip(actualCount)) {
        canvas.drawCircle(point, 2.5, Paint()..color = netWorthProjectionColor);
      }
    }

    if (selected case final i?) {
      final point = points[i];
      canvas.drawLine(
        Offset(point.dx, 0),
        Offset(point.dx, size.height),
        Paint()..color = AppColors.textOnInk.withValues(alpha: .35),
      );
      canvas.drawCircle(point, 5.5, Paint()..color = AppColors.textOnInk);
      canvas.drawCircle(
        point,
        3.5,
        Paint()
          ..color = i < actualCount ? AppColors.green : netWorthProjectionColor,
      );
    }
  }

  Paint _line(Color color) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.2
    ..strokeJoin = StrokeJoin.round;

  @override
  bool shouldRepaint(covariant NetWorthPainter old) =>
      !listEquals(old.points, points) ||
      old.actualCount != actualCount ||
      old.selected != selected;
}
