import 'package:cloud_firestore/cloud_firestore.dart';

/// Centralised Firestore paths. Everything is scoped under
/// `users/{uid}/…` and owned by that uid (enforced in Security Rules).
class FirestoreRefs {
  FirestoreRefs(this._db, this.uid);
  final FirebaseFirestore _db;
  final String uid;

  DocumentReference<Map<String, dynamic>> get userDoc =>
      _db.collection('users').doc(uid);

  CollectionReference<Map<String, dynamic>> get accounts =>
      userDoc.collection('accounts');
  CollectionReference<Map<String, dynamic>> get transactions =>
      userDoc.collection('transactions');
  CollectionReference<Map<String, dynamic>> get tags =>
      userDoc.collection('tags');
  CollectionReference<Map<String, dynamic>> get recurringRules =>
      userDoc.collection('recurringRules');
  CollectionReference<Map<String, dynamic>> get cardStatements =>
      userDoc.collection('cardStatements');
  CollectionReference<Map<String, dynamic>> get balanceAdjustments =>
      userDoc.collection('balanceAdjustments');

  CollectionReference<Map<String, dynamic>> subAccounts(String accountId) =>
      accounts.doc(accountId).collection('subAccounts');
}
