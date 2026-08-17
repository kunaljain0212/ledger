import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';

/// A white surface container with the design's hairline border and 16px radius.
class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    super.key,
    required this.child,
    this.padding,
    this.radius = Radii.card,
    this.color,
    this.clip = false,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final double radius;
  final Color? color;
  final bool clip;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      clipBehavior: clip ? Clip.antiAlias : Clip.none,
      decoration: BoxDecoration(
        color: color ?? AppColors.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: AppColors.hairline),
      ),
      child: child,
    );
  }
}

/// A small circular/rounded badge showing an account or tag initial/glyph.
class GlyphBadge extends StatelessWidget {
  const GlyphBadge({
    super.key,
    required this.glyph,
    required this.tone,
    this.size = 34,
    this.fontSize = 14,
    this.bold = true,
  });

  /// `[backgroundARGB, foregroundARGB]`.
  final List<int> tone;
  final String glyph;
  final double size;
  final double fontSize;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Color(tone[0]),
        borderRadius: BorderRadius.circular(Radii.badge),
      ),
      child: Text(
        glyph,
        textAlign: TextAlign.center,
        style: AppType.sans(fontSize,
            weight: bold ? FontWeight.w700 : FontWeight.w600,
            color: Color(tone[1])),
      ),
    );
  }
}

/// "SECTION" overline + optional trailing action, used above cards/lists.
class SectionHeader extends StatelessWidget {
  const SectionHeader(
    this.title, {
    super.key,
    this.trailing,
    this.onTrailingTap,
    this.overline = false,
  });

  final String title;
  final String? trailing;
  final VoidCallback? onTrailingTap;

  /// Uppercase tracked overline style (used for grouped lists) vs section title.
  final bool overline;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Insets.sm + 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Text(
              overline ? title.toUpperCase() : title,
              style: overline ? AppType.overline : AppType.sectionTitle,
            ),
          ),
          if (trailing != null)
            GestureDetector(
              onTap: onTrailingTap,
              child: Text(
                trailing!,
                style: AppType.sans(12,
                    weight: FontWeight.w500,
                    color: onTrailingTap != null
                        ? AppColors.green
                        : AppColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }
}

/// A filter/segment chip (design's `chip()` helper).
class LedgerChip extends StatelessWidget {
  const LedgerChip(this.label,
      {super.key, required this.selected, this.onTap});

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? AppColors.inkCard : AppColors.surface,
          borderRadius: BorderRadius.circular(9),
          border: selected ? null : Border.all(color: AppColors.hairlineStrong),
        ),
        child: Text(
          label,
          style: AppType.sans(12.5,
              weight: FontWeight.w500,
              color: selected ? AppColors.textOnInk : AppColors.neutralFg),
        ),
      ),
    );
  }
}

/// A status pill (statement status, transaction flags). Carries a text label,
/// never colour alone.
class StatusChip extends StatelessWidget {
  const StatusChip(this.label,
      {super.key, required this.bg, required this.fg});

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
      child: Text(
        label.toUpperCase(),
        // A state chip never wraps or breaks mid-label: whatever shares the row
        // gives up space first.
        softWrap: false,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppType.sans(9,
            weight: FontWeight.w600, color: fg, letterSpacing: 0.6),
      ),
    );
  }
}
