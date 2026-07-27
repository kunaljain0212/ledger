import 'package:flutter/material.dart';

/// Ledger colour tokens, extracted verbatim from the design reference
/// (`design/Ledger.dc.html`).
///
/// Design principle: **colour is never load-bearing.** Every amount and status
/// also carries a sign glyph or a text label, so these semantic colours are a
/// secondary cue only. See [MoneyText] and status chips.
abstract final class AppColors {
  // ── Surfaces ────────────────────────────────────────────────────────────
  /// Warm "paper" screen background.
  static const Color canvas = Color(0xFFF5F4F0);

  /// White card / list surface.
  static const Color surface = Color(0xFFFFFFFF);

  /// Subtle hovered/pressed surface.
  static const Color surfaceHover = Color(0xFFFAF9F5);

  /// Muted fill (segmented controls, key backdrop, chips).
  static const Color fill = Color(0xFFEDECE6);
  static const Color fillStrong = Color(0xFFEAE9E3);

  /// Dark hero card (net worth, credit card, statistics hero).
  static const Color inkCard = Color(0xFF15170F);

  /// Full-dark app-lock / gallery background.
  static const Color lockBg = Color(0xFF15170F);

  // ── Text ────────────────────────────────────────────────────────────────
  static const Color textPrimary = Color(0xFF171814);
  static const Color textSecondary = Color(0xFF6B6E66);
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
  static const Color neutralFg = Color(0xFF4C4F47);

  // ── Lines & scrims (rgba(23,24,20,·) over paper) ─────────────────────────
  static const Color hairline = Color(0x17171814); // .09
  static const Color hairlineStrong = Color(0x24171814); // .14
  static const Color scrim = Color(0x800A0B08); // rgba(10,11,8,.5)

  // ── Account badge tones (bg, fg) ─────────────────────────────────────────
  static const List<Color> toneBank = [Color(0xFFE4EAF6), Color(0xFF2A4A7C)];
  static const List<Color> toneBankAlt = [Color(0xFFFBE7E2), Color(0xFF9C4630)];
  static const List<Color> toneCash = [Color(0xFFEDECE6), Color(0xFF4C4F47)];
  static const List<Color> toneInvest = [Color(0xFFE7EEF9), Color(0xFF31558A)];
  static const List<Color> toneInvestAlt = [Color(0xFFE6F1EA), Color(0xFF1F5D3F)];
  static const List<Color> toneCardAlt = [Color(0xFFE3EAF0), Color(0xFF2C4655)];
}
