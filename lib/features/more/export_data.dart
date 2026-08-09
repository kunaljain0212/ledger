import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../data/csv_export.dart';
import '../../data/providers.dart';
import '../../domain/recurrence.dart' show isoDate, recurrenceToday;

/// More → Data → Export data: serialises the live ledger to CSV (transactions
/// + accounts/balances), writes temp files, and hands them to the OS share
/// sheet. Pure serialisation lives in `data/csv_export.dart`.
Future<void> exportLedgerData(BuildContext context, WidgetRef ref) async {
  final repo = ref.read(ledgerRepositoryProvider);

  if (repo.transactions.isEmpty && repo.subAccounts.isEmpty) {
    _snack(context, 'Nothing to export yet — the ledger is empty.');
    return;
  }

  final stamp = isoDate(recurrenceToday());
  try {
    final dir = await getTemporaryDirectory();
    final files = <XFile>[];

    final txCsv = transactionsCsv(repo);
    final txFile = File('${dir.path}/ledger-transactions-$stamp.csv');
    await txFile.writeAsString(txCsv);
    files.add(XFile(txFile.path, mimeType: 'text/csv'));

    final accFile = File('${dir.path}/ledger-accounts-$stamp.csv');
    await accFile.writeAsString(accountsCsv(repo));
    files.add(XFile(accFile.path, mimeType: 'text/csv'));

    final result = await SharePlus.instance.share(ShareParams(
      files: files,
      subject: 'Ledger export $stamp',
    ));

    if (!context.mounted) return;
    if (result.status == ShareResultStatus.success) {
      _snack(context,
          'Exported ${repo.transactions.length} transactions and ${repo.subAccounts.length} balances.');
    }
  } catch (_) {
    if (context.mounted) _snack(context, "Couldn't export — nothing was shared.");
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      content: Text(message, style: AppType.sans(13, color: AppColors.textOnInk)),
      backgroundColor: AppColors.inkCard,
      behavior: SnackBarBehavior.floating,
    ));
}
