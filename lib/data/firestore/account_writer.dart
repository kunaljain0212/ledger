import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/models/account.dart';

/// Writes accounts and their sub-accounts. Creating an account and its first
/// sub-account is a single batched write so an account never exists without the
/// sub-account that holds its balance (a bank account requires ≥1 sub-account;
/// the account total is always derived from sub-accounts, never typed).
class AccountWriter {
  AccountWriter(this._db, this._userAccounts);
  final FirebaseFirestore _db;
  final CollectionReference<Map<String, dynamic>> _userAccounts;

  /// Creates [account] with an initial sub-account named [subName] holding
  /// [openingBalanceMinor]. Returns the new account id.
  Future<String> createWithFirstSub({
    required Account account,
    required String subName,
    required int openingBalanceMinor,
  }) async {
    final acctRef = account.id.isEmpty ? _userAccounts.doc() : _userAccounts.doc(account.id);
    final subRef = acctRef.collection('subAccounts').doc();

    final sub = SubAccount(
      id: subRef.id,
      accountId: acctRef.id,
      name: subName,
      currency: account.currency,
      openingBalanceMinor: openingBalanceMinor,
      currentBalanceMinor: openingBalanceMinor,
    );

    final batch = _db.batch();
    batch.set(acctRef, {
      ...account.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'lastBalanceUpdate': FieldValue.serverTimestamp(),
    });
    batch.set(subRef, {
      ...sub.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    await batch.commit();
    return acctRef.id;
  }

  /// Edits account fields (name, type, institution, colour, net-worth
  /// inclusion). Merge-write keeps `createdAt` and balances untouched.
  Future<void> update(String accountId, Map<String, dynamic> fields) =>
      _userAccounts.doc(accountId).set({
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

  /// Archives (soft-hides) an account without touching its history.
  Future<void> archive(String accountId, {bool archived = true}) =>
      update(accountId, {'archived': archived});

  /// Permanently deletes an account and all its sub-accounts. Destructive —
  /// callers must confirm. Existing transactions keep their denormalised labels.
  Future<void> delete(String accountId) async {
    final subs = await _userAccounts.doc(accountId).collection('subAccounts').get();
    final batch = _db.batch();
    for (final d in subs.docs) {
      batch.delete(d.reference);
    }
    batch.delete(_userAccounts.doc(accountId));
    await batch.commit();
  }

  /// Adds a sub-account holding [openingBalanceMinor]. Returns its id.
  Future<String> addSubAccount(
    String accountId, {
    required String name,
    int openingBalanceMinor = 0,
    String? currency,
  }) async {
    final ref = _userAccounts.doc(accountId).collection('subAccounts').doc();
    final sub = SubAccount(
      id: ref.id,
      accountId: accountId,
      name: name,
      currency: currency,
      openingBalanceMinor: openingBalanceMinor,
      currentBalanceMinor: openingBalanceMinor,
    );
    await ref.set({
      ...sub.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Edits a sub-account's fields (e.g. rename). Balances are changed only
  /// through the reconcile/transaction paths, never here.
  Future<void> updateSubAccount(
          String accountId, String subId, Map<String, dynamic> fields) =>
      _userAccounts.doc(accountId).collection('subAccounts').doc(subId).set({
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

  /// Archives a sub-account (kept for history; hidden from active lists).
  Future<void> archiveSubAccount(String accountId, String subId,
          {bool archived = true}) =>
      updateSubAccount(accountId, subId, {'archived': archived});
}
