/// Amount entry that may contain arithmetic, e.g. `250+150` or `1200÷4`.
///
/// Operands are major units with up to two decimals; the result is in minor
/// units (paise). `×`/`÷` bind tighter than `+`/`−`. Sums stay in integer
/// paise; products and quotients round to the nearest paisa.
abstract final class AmountExpression {
  /// Operator glyphs as shown in the field and on the operator bar.
  static const String plus = '+', minus = '−', times = '×', divide = '÷';
  static const String operators = '$plus$minus$times$divide';

  /// Largest amount accepted (≤ 9 integer digits, matching the entry cap).
  static const int maxMinor = 99999999999;

  static bool isOperator(String ch) => operators.contains(ch);

  /// True when [text] holds an operator, i.e. it is a sum and not a number.
  static bool hasOperator(String text) => text.split('').any(isOperator);

  /// Maps keyboard spellings (`-`, `*`, `x`, `/`, `,`) onto the canonical
  /// glyphs; one char in, one char out, so cursor offsets survive.
  static String normalize(String text) => text
      .replaceAll('-', minus)
      .replaceAll('*', times)
      .replaceAll('x', times)
      .replaceAll('X', times)
      .replaceAll('/', divide)
      .replaceAll(',', '.');

  /// Evaluates [text] to minor units. A trailing operator is ignored so the
  /// preview holds steady mid-typing (`250+` → 25000). Null when the text is
  /// empty, malformed, divides by zero, or exceeds [maxMinor].
  static int? evaluate(String text) {
    final src = normalize(text.replaceAll(' ', ''));
    final operands = <int>[];
    final ops = <String>[];
    var current = StringBuffer();
    for (final ch in src.split('')) {
      if (isOperator(ch)) {
        final v = _operand(current.toString());
        if (v == null) return null; // leading or doubled operator
        operands.add(v);
        ops.add(ch);
        current = StringBuffer();
      } else {
        current.write(ch);
      }
    }
    final last = current.toString();
    if (last.isEmpty) {
      if (operands.isEmpty) return null;
      ops.removeLast(); // trailing operator
    } else {
      final v = _operand(last);
      if (v == null) return null;
      operands.add(v);
    }

    // First pass: × and ÷ fold into the operand on their left.
    final terms = <int>[operands.first];
    final signs = <String>[];
    for (var i = 0; i < ops.length; i++) {
      final rhs = operands[i + 1];
      if (ops[i] == times || ops[i] == divide) {
        final lhs = terms.removeLast();
        if (ops[i] == divide && rhs == 0) return null;
        final v = ops[i] == times ? lhs / 100 * rhs : lhs * 100 / rhs;
        if (v.abs() > maxMinor) return null;
        terms.add(v.round());
      } else {
        terms.add(rhs);
        signs.add(ops[i]);
      }
    }
    // Second pass: + and − left to right.
    var total = terms.first;
    for (var i = 0; i < signs.length; i++) {
      total += signs[i] == plus ? terms[i + 1] : -terms[i + 1];
    }
    return total.abs() > maxMinor ? null : total;
  }

  /// Parses one operand (`'120'`, `'99.5'`, `'.5'`, `'250.'`) to minor units.
  static int? _operand(String s) {
    if (!RegExp(r'^(\d+\.?\d{0,2}|\.\d{1,2})$').hasMatch(s)) return null;
    final dot = s.indexOf('.');
    final intPart = dot < 0 ? s : s.substring(0, dot);
    final frac = (dot < 0 ? '' : s.substring(dot + 1)).padRight(2, '0');
    return int.parse(intPart.isEmpty ? '0' : intPart) * 100 + int.parse(frac);
  }
}
