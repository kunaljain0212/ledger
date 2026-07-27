import 'package:flutter/material.dart';

/// Ledger colour tokens, extracted verbatim from the design reference
/// (`design/Ledger.dc.html`) with a derived dark mapping.
///
/// Design principle: **colour is never load-bearing.** Every amount and status
/// also carries a sign glyph or a text label, so these semantic colours are a
/// secondary cue only. See [MoneyText] and status chips.
///
/// The token layer is brightness-aware: [brightness] is set by the app root
/// whenever the effective theme resolves (System/Light/Dark), and the
/// surface/text tokens switch accordingly. Accent tokens (green, terracotta,
/// amber) and the pastel chip pairs are shared across both modes.
abstract final class AppColors {
  /// Effective brightness, set by the app root before the tree builds.
  static Brightness brightness = Brightness.light;
  static bool get _d => brightness == Brightness.dark;

  // ── Surfaces ────────────────────────────────────────────────────────────
  /// Warm "paper" screen background (dark: warm near-black ink).
  static Color get canvas =>
      _d ? const Color(0xFF14160F) : const Color(0xFFF5F4F0);

  /// Card / list surface.
  static Color get surface =>
      _d ? const Color(0xFF1D1F17) : const Color(0xFFFFFFFF);

  /// Subtle hovered/pressed surface.
  static Color get surfaceHover =>
      _d ? const Color(0xFF23251C) : const Color(0xFFFAF9F5);

  /// Muted fill (segmented controls, key backdrop, chips).
  static Color get fill =>
      _d ? const Color(0xFF272921) : const Color(0xFFEDECE6);
  static Color get fillStrong =>
      _d ? const Color(0xFF2E3128) : const Color(0xFFEAE9E3);

  /// Dark hero card (net worth, credit card, statistics hero). In dark mode it
  /// lifts slightly above the canvas so the hero still reads as a card.
  static Color get inkCard =>
      _d ? const Color(0xFF24271E) : const Color(0xFF15170F);

  /// Full-dark app-lock / gallery background (same in both modes).
  static const Color lockBg = Color(0xFF15170F);

  // ── Text ────────────────────────────────────────────────────────────────
  static Color get textPrimary =>
      _d ? const Color(0xFFF2F1EC) : const Color(0xFF171814);
  static Color get textSecondary =>
      _d ? const Color(0xFFAEB1A6) : const Color(0xFF6B6E66);

  // Mid-tone greys that read on both paper and ink; kept const because they
  // appear in const widget contexts across feature screens.
  static const Color textTertiary = Color(0xFF8A8D84);
  static const Color textQuaternary = Color(0xFFA0A398);
  static const Color textOnInk = Color(0xFFF2F1EC);

  // ── Brand / semantic ──────────────────────────────────────────────────
  /// Green — brand, income, positive, primary actions.
  static const Color green = Color(0xFF1F5D3F);
  static const Color greenHover = Color(0xFF256B49);
  static const Color greenOnInk = Color(0xFF9FD0AF);
  static const Color greenSoft = Color(0xFF8FBF9F);
  static const Color greenTintBg = Color(0xFFE6F1EA);
  static const Color greenTintFg = Color(0xFF1F5D3F);

  /// Terracotta — expense, negative, destructive.
  static const Color terracotta = Color(0xFFA8402C);
  static const Color terracottaText = Color(0xFF8C3423);
  static const Color terracottaSoft = Color(0xFFC9836F);
  static const Color terracottaOnInk = Color(0xFFE9A895);
  static const Color terracottaTintBg = Color(0xFFFBEFEB);

  /// Amber — warnings, balance adjustments, "review" states.
  static const Color amber = Color(0xFF8A5A12);
  static const Color amberText = Color(0xFF7A5211);
  static const Color amberTintBg = Color(0xFFFBF3E2);

  /// Neutral chip (transfers).
  static Color get neutralFg =>
      _d ? const Color(0xFFC2C5BA) : const Color(0xFF4C4F47);

  // ── Lines & scrims ───────────────────────────────────────────────────────
  /// Translucent mid-tone hairline that reads on both paper and ink surfaces
  /// (kept const because it appears in const BoxDecorations across screens).
  static const Color hairline = Color(0x2E888578);
  static Color get hairlineStrong =>
      _d ? const Color(0x3DF2F1EC) : const Color(0x24171814);
  static const Color scrim = Color(0x800A0B08); // rgba(10,11,8,.5)

  // ── Account badge tones (bg, fg) — pastel pairs, shared across modes ─────
  static const List<Color> toneBank = [Color(0xFFE4EAF6), Color(0xFF2A4A7C)];
  static const List<Color> toneBankAlt = [Color(0xFFFBE7E2), Color(0xFF9C4630)];
  static const List<Color> toneCash = [Color(0xFFEDECE6), Color(0xFF4C4F47)];
  static const List<Color> toneInvest = [Color(0xFFE7EEF9), Color(0xFF31558A)];
  static const List<Color> toneInvestAlt = [Color(0xFFE6F1EA), Color(0xFF1F5D3F)];
  static const List<Color> toneCardAlt = [Color(0xFFE3EAF0), Color(0xFF2C4655)];
}
