import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/money/amount_expression.dart';
import 'package:ledger/widgets/amount_input.dart';

void main() {
  test('evaluates amount sums to minor units', () {
    int? e(String s) => AmountExpression.evaluate(s);
    expect(e('400'), 40000);
    expect(e('99.5'), 9950);
    expect(e('250+150'), 40000);
    expect(e('250 + 150'), 40000);
    expect(e('99.99+0.01'), 10000);
    expect(e('500−120.5'), 37950);
    expect(e('500-120.5'), 37950);
    expect(e('100+20×3'), 16000); // × before +
    expect(e('1200÷4'), 30000);
    expect(e('100÷3'), 3333); // rounds to the paisa
    expect(e('250+'), 25000); // trailing operator ignored
    expect(e('100−200'), -10000); // caller rejects ≤ 0
    expect(e(''), isNull);
    expect(e('+5'), isNull);
    expect(e('5++5'), isNull);
    expect(e('1÷0'), isNull);
    expect(e('999999999×999999999'), isNull); // over the cap
  });

  test('formatter normalizes operators and rejects malformed entry', () {
    final f = AmountInputFormatter();
    String fmt(String old, String next) => f
        .formatEditUpdate(TextEditingValue(text: old), TextEditingValue(text: next))
        .text;
    expect(fmt('250', '250+'), '250+');
    expect(fmt('250', '250-'), '250−');
    expect(fmt('250', '250*'), '250×');
    expect(fmt('250', '250/'), '250÷');
    expect(fmt('', '+'), '');
    expect(fmt('250+', '250++'), '250+');
    expect(fmt('99.99', '99.999'), '99.99');
    expect(fmt('250+1.5', '250+1.55'), '250+1.55');
  });

  testWidgets('operator bar appears on focus and inserts at the cursor', (tester) async {
    final ctrl = TextEditingController();
    final focus = FocusNode();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          TextField(controller: ctrl, focusNode: focus, inputFormatters: [AmountInputFormatter()]),
          AmountOperatorBar(controller: ctrl, focusNode: focus),
        ]),
      ),
    ));
    expect(find.text('+'), findsNothing);
    await tester.enterText(find.byType(TextField), '250');
    await tester.pump();
    await tester.tap(find.text('×'));
    await tester.tap(find.text('+')); // replaces the operator just typed
    await tester.pump();
    expect(ctrl.text, '250+');
    expect(focus.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), '250+150');
    expect(AmountExpression.evaluate(ctrl.text), 40000);
  });
}
