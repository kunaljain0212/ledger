import 'package:flutter/material.dart';

import '../core/money/money.dart';
import '../core/money/money_formatter.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_typography.dart';

/// How the sign of a money value is rendered.
enum SignMode {
  /// Only negatives show a `−` glyph (balances, totals).
  negativeOnly,

  /// Both `+` and `−` are shown (flow rows: income/expense/refund).
  flow,

  /// No sign at all (transfers/adjustments — analytics-neutral).
  none,
}

/// Renders a [Money] value with an explicit sign glyph and, for accessibility,
/// a semantic label — so colour is never the only signal.
class MoneyText extends StatelessWidget {
  const MoneyText(
    this.money, {
    super.key,
    this.style,
    this.serif = false,
    this.serifSize = 40,
    this.sign = SignMode.negativeOnly,
    this.hidden = false,
    this.color,
    this.semanticPrefix,
  });

  final Money money;
  final TextStyle? style;
  final bool serif;
  final double serifSize;
  final SignMode sign;
  final bool hidden;
  final Color? color;

  /// Prepended in the screen-reader label, e.g. "Net worth".
  final String? semanticPrefix;

  String get _text {
    if (hidden) return MoneyFormatter.hiddenMask;
    return switch (sign) {
      SignMode.negativeOnly => MoneyFormatter.signed(money),
      SignMode.flow => MoneyFormatter.withFlowSign(money),
      SignMode.none => MoneyFormatter.magnitude(money),
    };
  }

  @override
  Widget build(BuildContext context) {
    final resolved = serif
        ? AppType.serif(serifSize, color: color ?? AppColors.textPrimary)
        : (style ?? AppType.amount).copyWith(color: color);
    return Semantics(
      label: hidden
          ? '${semanticPrefix ?? ''} amount hidden'.trim()
          : _semanticLabel(),
      excludeSemantics: true,
      child: Text(_text, style: resolved, maxLines: 1),
    );
  }

  String _semanticLabel() {
    final magnitude = MoneyFormatter.magnitude(money);
    final direction = money.isNegative
        ? (sign == SignMode.none ? '' : 'minus ')
        : (sign == SignMode.flow ? 'plus ' : '');
    final prefix = semanticPrefix == null ? '' : '$semanticPrefix, ';
    return '$prefix$direction$magnitude';
  }
}
