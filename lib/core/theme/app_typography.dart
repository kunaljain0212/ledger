import 'package:flutter/widgets.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_colors.dart';

/// Typography tokens.
///
/// - **DM Sans** for all UI text.
/// - **Instrument Serif** for hero numbers (net worth, transaction amount,
///   account totals) — the design's signature.
///
/// Numeric styles enable tabular + lining figures so digits align in columns
/// (the design's `.num` class: `font-feature-settings:"tnum" 1,"lnum" 1`).
abstract final class AppType {
  static const List<FontFeature> _num = [
    FontFeature.tabularFigures(),
    FontFeature.enable('lnum'),
  ];

  static TextStyle sans(
    double size, {
    FontWeight weight = FontWeight.w400,
    Color? color,
    double? height,
    double? letterSpacing,
    bool numeric = false,
  }) {
    return GoogleFonts.dmSans(
      fontSize: size,
      fontWeight: weight,
      color: color ?? AppColors.textPrimary,
      height: height,
      letterSpacing: letterSpacing,
      fontFeatures: numeric ? _num : null,
    );
  }

  /// Instrument Serif — hero numerals.
  static TextStyle serif(
    double size, {
    Color? color,
    double height = 1.1,
    FontStyle style = FontStyle.normal,
  }) {
    return GoogleFonts.instrumentSerif(
      fontSize: size,
      color: color ?? AppColors.textPrimary,
      height: height,
      fontStyle: style,
      fontFeatures: _num,
    );
  }

  // ── Common named styles ─────────────────────────────────────────────────
  static TextStyle get screenTitle =>
      sans(26, weight: FontWeight.w600, height: 1.2);
  static TextStyle get sectionTitle => sans(14, weight: FontWeight.w600);
  static TextStyle get overline => sans(10,
      weight: FontWeight.w600,
      color: AppColors.textTertiary,
      letterSpacing: 1.3);
  static TextStyle get rowTitle => sans(13.5, weight: FontWeight.w500, height: 1.3);
  static TextStyle get rowMeta =>
      sans(11, color: AppColors.textTertiary, height: 1.3);
  static TextStyle get amount =>
      sans(13.5, weight: FontWeight.w600, numeric: true);
  static TextStyle get label => sans(12, color: AppColors.textTertiary);
}
