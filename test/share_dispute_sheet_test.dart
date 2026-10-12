import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/features/friends/components/share_dispute_sheet.dart';

void main() {
  testWidgets('returns the optional dispute reason', (tester) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showShareDisputeSheet(
                  context,
                  friendName: 'Ketan',
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Reason (optional)'), findsOneWidget);
    expect(find.textContaining('balance with Ketan'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('share-dispute-note')),
      '  I only had water  ',
    );
    await tester.tap(find.text('Dispute share'));
    await tester.pumpAndSettle();

    expect(result, 'I only had water');
    expect(tester.takeException(), isNull);
  });
}
