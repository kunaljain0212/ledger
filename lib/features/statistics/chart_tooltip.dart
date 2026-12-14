import 'package:flutter/material.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';

/// Positions a tooltip bubble just above [anchor], clamped so it never
/// overflows the chart's bounds horizontally or vertically.
class ChartTooltipLayout extends SingleChildLayoutDelegate {
  ChartTooltipLayout(this.anchor, {this.gap = 8});

  /// The point (in the chart's local coordinates) the bubble points at.
  final Offset anchor;

  /// Vertical distance between the anchor and the bubble's bottom edge.
  final double gap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX = (size.width - childSize.width).clamp(0.0, double.infinity);
    final maxY = (size.height - childSize.height).clamp(0.0, double.infinity);
    final x = (anchor.dx - childSize.width / 2).clamp(0.0, maxX);
    final y = (anchor.dy - childSize.height - gap).clamp(0.0, maxY);
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(covariant ChartTooltipLayout old) =>
      old.anchor != anchor || old.gap != gap;
}

/// A small floating bubble shown over a chart when a point/bar is selected.
///
/// [onInk] flips the palette: `true` renders a light surface bubble (for use on
/// the dark ink hero card), `false` renders an ink bubble (for use on light
/// surface cards). Both variants resolve through [AppColors], so they adapt to
/// dark mode automatically.
///
/// The bubble carries a [Semantics] label mirroring its visible text so screen
/// readers announce the same data the tooltip shows.
class ChartTooltipBubble extends StatelessWidget {
  const ChartTooltipBubble({
    super.key,
    required this.semanticsLabel,
    required this.onInk,
    required this.children,
  });

  final String semanticsLabel;
  final bool onInk;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      liveRegion: true,
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: onInk ? AppColors.surface : AppColors.inkCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.hairlineStrong),
            boxShadow: const [
              BoxShadow(
                color: Color(0x30000000),
                blurRadius: 12,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// Formats the change between two consecutive chart values as a compact
/// "+12% vs Jun" string (percent when the base allows it, absolute delta
/// otherwise; absolute deltas are suppressed while balances are hidden).
String? chartDeltaVs(
  int cur,
  int prev,
  String vsLabel, {
  required bool hidden,
}) {
  final diff = cur - prev;
  if (diff == 0) return 'No change vs $vsLabel';
  final sign = diff > 0 ? '+' : '−';
  if (prev != 0) {
    final pct = diff.abs() / prev.abs() * 100;
    final s = pct >= 10 ? pct.round().toString() : pct.toStringAsFixed(1);
    return '$sign$s% vs $vsLabel';
  }
  if (hidden) return null; // Don't leak an absolute amount through the delta.
  return '$sign${MoneyFormatter.magnitude(Money(diff))} vs $vsLabel';
}
