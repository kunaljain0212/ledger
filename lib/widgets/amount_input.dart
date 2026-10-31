import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/money/amount_expression.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_typography.dart';

/// Restricts amount entry to operands joined by [AmountExpression] operators:
/// each operand has at most [maxIntDigits] integer digits and two decimals,
/// and an operator may not lead or repeat (`250+150`, `99.5×2`, `1200÷`).
class AmountInputFormatter extends TextInputFormatter {
  AmountInputFormatter({this.maxIntDigits = 9});
  final int maxIntDigits;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (newValue.text.contains(' ')) return oldValue;
    final text = AmountExpression.normalize(newValue.text);
    const op = '[${AmountExpression.operators}]';
    final operand = '\\d{0,$maxIntDigits}(\\.\\d{0,2})?';
    final ok = text.isEmpty ||
        (RegExp('^$operand($op$operand)*\$').hasMatch(text) &&
            !RegExp('^$op|$op$op').hasMatch(text));
    return ok ? newValue.copyWith(text: text) : oldValue;
  }
}

/// A `+ − × ÷` row shown while [focusNode] has focus, so a sum like
/// `250 + 150` can be typed on a numeric keypad that has no operator keys.
/// Tapping an operator inserts it at the cursor, replacing an operator just
/// before it; it does nothing on an empty field.
class AmountOperatorBar extends StatelessWidget {
  const AmountOperatorBar({super.key, required this.controller, required this.focusNode});
  final TextEditingController controller;
  final FocusNode focusNode;

  void _insert(String op) {
    final v = controller.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    var before = v.text.substring(0, sel.start);
    final after = v.text.substring(sel.end);
    if (before.isEmpty) return;
    if (AmountExpression.isOperator(before[before.length - 1])) {
      before = before.substring(0, before.length - 1);
    }
    controller.value = TextEditingValue(
      text: '$before$op$after',
      selection: TextSelection.collapsed(offset: before.length + 1),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: focusNode,
        builder: (context, _) => !focusNode.hasFocus
            ? const SizedBox.shrink()
            // Counts as part of the field, so a tap never dismisses the keyboard.
            : TextFieldTapRegion(
                child: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    for (final op in AmountExpression.operators.split(''))
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Material(
                          color: AppColors.surface,
                          shape: const StadiumBorder(side: BorderSide(color: AppColors.hairline)),
                          child: InkWell(
                            customBorder: const StadiumBorder(),
                            canRequestFocus: false,
                            onTap: () => _insert(op),
                            child: SizedBox(
                              width: 48,
                              height: 34,
                              child: Center(
                                child: Text(op,
                                    semanticsLabel: switch (op) {
                                      AmountExpression.plus => 'plus',
                                      AmountExpression.minus => 'minus',
                                      AmountExpression.times => 'times',
                                      _ => 'divided by',
                                    },
                                    style: AppType.sans(18,
                                        weight: FontWeight.w500, color: AppColors.textSecondary)),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
      );
}
