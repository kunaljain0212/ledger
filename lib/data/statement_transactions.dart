import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/ledger_transaction.dart';
import 'firestore/firebase_providers.dart';

/// Statement membership is independent of the home/activity paging window.
final statementTransactionsProvider = StreamProvider.autoDispose
    .family<List<LedgerTransaction>, String>((ref, statementId) {
      final refs = ref.watch(firestoreRefsProvider);
      if (refs == null) return const Stream.empty();
      return refs.transactions
          .where('statementId', isEqualTo: statementId)
          .snapshots()
          .map(
            (snap) =>
                [
                    for (final doc in snap.docs)
                      LedgerTransaction.fromMap(doc.id, doc.data()),
                  ].where((txn) => !txn.deleted).toList()
                  ..sort((a, b) => b.date.compareTo(a.date)),
          );
    });
