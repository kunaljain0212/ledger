import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../domain/models/tag.dart';
import '../sample/sample_data.dart';
import 'firestore_refs.dart';

/// Seeds a brand-new user document. On first sign-in we write:
/// - the 11 default tags,
/// - (in dev) the design sample accounts/sub-accounts/transactions.
///
/// Idempotent: guarded by a `seeded` flag on the user doc so re-launches never
/// duplicate data. The sample ledger is omitted unless built with
/// `--dart-define=SEED_SAMPLE=true` — a real user starts empty.
///
/// `schemaVersion` 2 marks a user created after the onboarding flow shipped:
/// such a user still owes the setup step until `onboardingComplete` is set.
/// Older seeded users (version 1) are treated as already onboarded.
class FirestoreSeeder {
  FirestoreSeeder(this._db, this.refs);
  final FirebaseFirestore _db;
  final FirestoreRefs refs;

  Future<void> seedIfNeeded(
      {bool includeSampleLedger = const bool.fromEnvironment('SEED_SAMPLE')}) async {
    final userSnap = await refs.userDoc.get();
    if (userSnap.exists && (userSnap.data()?['seeded'] == true)) {
      // Already seeded — backfill any collections added in later versions so
      // existing accounts pick up new sample data (idempotent).
      if (includeSampleLedger) await _backfill();
      return;
    }

    final batch = _db.batch();

    // Always seed the default tags.
    for (final tag in Tag.seedDefaults()) {
      batch.set(refs.tags.doc(tag.id), tag.toMap());
    }

    if (includeSampleLedger) {
      for (final a in SampleData.accounts) {
        batch.set(refs.accounts.doc(a.id), a.toMap());
      }
      for (final s in SampleData.subAccounts) {
        batch.set(refs.subAccounts(s.accountId).doc(s.id), s.toMap());
      }
      for (final t in SampleData.transactions) {
        batch.set(refs.transactions.doc(t.id), {
          ...t.toMap(),
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      for (final r in SampleData.recurringRules) {
        batch.set(refs.recurringRules.doc(r.id), {
          ...r.toMap(),
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      for (final s in SampleData.statements) {
        batch.set(refs.cardStatements.doc(s.id), {
          ...s.toMap(),
          'generatedAt': FieldValue.serverTimestamp(),
        });
      }
    }

    batch.set(refs.userDoc, {
      'seeded': true,
      'schemaVersion': 2,
      'createdAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    await batch.commit();
    if (kDebugMode) debugPrint('[Ledger] seeded user ${refs.uid}');
  }

  /// Writes sample recurring rules + statements if those collections are empty,
  /// for users seeded before those collections existed. Idempotent.
  Future<void> _backfill() async {
    final rules = await refs.recurringRules.limit(1).get();
    if (rules.docs.isEmpty) {
      final batch = _db.batch();
      for (final r in SampleData.recurringRules) {
        batch.set(refs.recurringRules.doc(r.id), {
          ...r.toMap(),
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }
    final stmts = await refs.cardStatements.limit(1).get();
    if (stmts.docs.isEmpty) {
      final batch = _db.batch();
      for (final s in SampleData.statements) {
        batch.set(refs.cardStatements.doc(s.id), {
          ...s.toMap(),
          'generatedAt': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }
  }
}
