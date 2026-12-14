import 'money.dart';

/// Formats [Money] for display. All formatting lives in the presentation layer;
/// the domain only ever deals in minor units.
///
/// INR uses the Indian grouping system (lakh/crore): `₹8,42,500`,
/// `₹1,24,000`, `₹4,32,17,85,000` — i.e. the last three digits grouped, then
/// every two digits, matching the design's `fmt()`.
abstract final class MoneyFormatter {
  /// Mask shown when hidden-balance mode is on.
  static const String hiddenMask = '••••••';

  /// Symbol of the ledger currency, for amount-entry prefixes and labels.
  static String get ledgerSymbol => symbol(Money.ledgerCurrency).trim();

  static String symbol(String currency) {
    switch (currency) {
      case 'INR':
        return '₹';
      case 'USD':
        return r'$';
      case 'EUR':
        return '€';
      case 'GBP':
        return '£';
      case 'SGD':
        return r'S$';
      case 'CAD':
        return r'CA$';
      case 'AUD':
        return r'A$';
      default:
        return '$currency ';
    }
  }

  /// Groups an already-stringified non-negative integer of major units.
  static String _group(String digits, String currency) {
    if (currency != 'INR') {
      // Western grouping for non-INR currencies.
      final buf = StringBuffer();
      for (int i = 0; i < digits.length; i++) {
        if (i != 0 && (digits.length - i) % 3 == 0) buf.write(',');
        buf.write(digits[i]);
      }
      return buf.toString();
    }
    if (digits.length <= 3) return digits;
    final last3 = digits.substring(digits.length - 3);
    final rest = digits.substring(0, digits.length - 3);
    final grouped =
        rest.replaceAllMapped(RegExp(r'\B(?=(\d{2})+(?!\d))'), (m) => ',');
    return '$grouped,$last3';
  }

  /// Formats a magnitude (no sign) with symbol, e.g. `₹1,24,500`.
  ///
  /// Whole amounts render without a fraction; fractional amounts keep their
  /// full minor-unit precision (`₹99.99`, never truncated to `₹99`).
  static String magnitude(Money m) {
    final decimals = m.decimals;
    final perMajor = decimals == 0 ? 1 : (decimals == 3 ? 1000 : 100);
    final minor = m.abs.minorUnits;
    final major = minor ~/ perMajor;
    final frac = minor % perMajor;
    final grouped = _group(major.toString(), m.currency);
    if (frac == 0) return '${symbol(m.currency)}$grouped';
    return '${symbol(m.currency)}$grouped.${frac.toString().padLeft(decimals, '0')}';
  }

  /// Formats with a leading minus glyph for negative values: `−₹2,320`.
  /// Uses the U+2212 MINUS SIGN, matching the design.
  static String signed(Money m, {bool hidden = false}) {
    if (hidden) return hiddenMask;
    final mag = magnitude(m);
    return m.isNegative ? '−$mag' : mag;
  }

  /// Formats with an explicit `+`/`−` for flow amounts (income/expense rows).
  static String withFlowSign(Money m, {bool hidden = false}) {
    if (hidden) return hiddenMask;
    final mag = magnitude(m);
    if (m.isNegative) return '−$mag';
    if (m.isPositive) return '+$mag';
    return mag;
  }
}
