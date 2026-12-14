import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';

/// A shimmering placeholder block, used wherever real numbers are still being
/// fetched. Showing a shimmer (rather than a stale or zeroed figure) keeps a
/// refresh from looking like the amounts changed on their own.
class ShimmerBox extends StatefulWidget {
  const ShimmerBox({
    super.key,
    required this.width,
    required this.height,
    this.radius = 6,
    this.onInk = false,
  });

  final double width;
  final double height;
  final double radius;

  /// Lighter tones for placement on the dark hero cards.
  final bool onInk;

  @override
  State<ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.onInk
        ? AppColors.textOnInk.withValues(alpha: .12)
        : AppColors.fill;
    final highlight = widget.onInk
        ? AppColors.textOnInk.withValues(alpha: .22)
        : AppColors.fillStrong;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        // Sweep the highlight left → right across the block.
        final t = _c.value * 2 - 1;
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            gradient: LinearGradient(
              begin: Alignment(t - 1, 0),
              end: Alignment(t + 1, 0),
              colors: [base, highlight, base],
              stops: const [0.1, 0.5, 0.9],
            ),
          ),
        );
      },
    );
  }
}

/// A stack of shimmer lines standing in for a list of rows while it loads.
class ShimmerRows extends StatelessWidget {
  const ShimmerRows({
    super.key,
    this.rows = 3,
    this.height = 14,
    this.rowPadding = const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
  });

  final int rows;
  final double height;
  final EdgeInsets rowPadding;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < rows; i++)
          Container(
            padding: rowPadding,
            decoration: BoxDecoration(
              border: i != rows - 1
                  ? const Border(bottom: BorderSide(color: AppColors.hairline))
                  : null,
            ),
            child: Row(
              children: [
                ShimmerBox(width: 30, height: 30, radius: Radii.badge),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ShimmerBox(width: 120, height: height),
                      const SizedBox(height: 6),
                      ShimmerBox(width: 70, height: height - 4),
                    ],
                  ),
                ),
                ShimmerBox(width: 54, height: height),
              ],
            ),
          ),
      ],
    );
  }
}

/// A button that owns its own in-flight state: while [onTap]'s future is
/// running it shows a spinner and refuses further taps, so a screen or sheet
/// never closes (and no confirmation ever appears) before the write lands.
///
/// The caller decides what happens after the await — including popping the
/// sheet — which is why [onTap] returns a `Future`.
class BusyButton extends StatefulWidget {
  const BusyButton({
    super.key,
    required this.label,
    required this.onTap,
    this.color,
    this.foreground,
    this.outline = false,
    this.height = 44,
    this.fontSize = 13.5,
    this.expand = true,
    this.enabled = true,
  });

  final String label;

  /// Null disables the button (same visual as `enabled: false`).
  final Future<void> Function()? onTap;

  /// Fill colour; defaults to the ink CTA.
  final Color? color;
  final Color? foreground;
  final bool outline;
  final double height;
  final double fontSize;
  final bool expand;
  final bool enabled;

  @override
  State<BusyButton> createState() => _BusyButtonState();
}

class _BusyButtonState extends State<BusyButton> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy || !widget.enabled || widget.onTap == null) return;
    setState(() => _busy = true);
    try {
      await widget.onTap!();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.enabled && widget.onTap != null && !_busy;
    final bg = widget.outline
        ? AppColors.surface
        : (live ? (widget.color ?? AppColors.inkCard) : AppColors.fill);
    final fg = widget.outline
        ? AppColors.textPrimary
        : (live
              ? (widget.foreground ?? AppColors.textOnInk)
              : AppColors.textQuaternary);
    return Semantics(
      button: true,
      enabled: live,
      label: widget.label,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: _run,
        child: Container(
          width: widget.expand ? double.infinity : null,
          height: widget.height,
          alignment: Alignment.center,
          padding: widget.expand
              ? null
              : const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(Radii.button),
            border: widget.outline
                ? Border.all(color: AppColors.hairlineStrong)
                : null,
          ),
          child: _busy
              ? SizedBox(
                  width: widget.fontSize + 3,
                  height: widget.fontSize + 3,
                  child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                )
              : Text(
                  widget.label,
                  style: AppType.sans(
                    widget.fontSize,
                    weight: FontWeight.w600,
                    color: fg,
                  ),
                ),
        ),
      ),
    );
  }
}

/// Small inline busy affordance for text-style actions (Revoke, Reject, …).
class BusyTextAction extends StatefulWidget {
  const BusyTextAction({
    super.key,
    required this.label,
    required this.onTap,
    required this.color,
    this.fontSize = 12,
  });

  final String label;
  final Future<void> Function() onTap;
  final Color color;
  final double fontSize;

  @override
  State<BusyTextAction> createState() => _BusyTextActionState();
}

class _BusyTextActionState extends State<BusyTextAction> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    if (_busy) {
      return SizedBox(
        width: widget.fontSize + 4,
        height: widget.fontSize + 4,
        child: CircularProgressIndicator(strokeWidth: 2, color: widget.color),
      );
    }
    return GestureDetector(
      onTap: () async {
        setState(() => _busy = true);
        try {
          await widget.onTap();
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      },
      child: Text(
        widget.label,
        style: AppType.sans(
          widget.fontSize,
          weight: FontWeight.w500,
          color: widget.color,
        ),
      ),
    );
  }
}

/// A thin indeterminate bar for "this list is refreshing in the background".
/// Kept out of the layout flow height-wise (3px) so content doesn't jump.
class RefreshBar extends StatelessWidget {
  const RefreshBar({super.key, this.active = true});
  final bool active;

  @override
  Widget build(BuildContext context) {
    if (!active) return const SizedBox(height: 3);
    return const SizedBox(
      height: 3,
      child: LinearProgressIndicator(
        minHeight: 3,
        color: AppColors.green,
        backgroundColor: Colors.transparent,
      ),
    );
  }
}
