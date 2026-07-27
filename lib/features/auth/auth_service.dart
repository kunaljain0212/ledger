import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Firebase identity — answers "which cloud user owns this data". This is a
/// **separate layer** from the on-device app lock (biometric/PIN), which only
/// answers "may the person holding this device open the app".
///
/// Identity strategy (ADR-0001): start with **anonymous** auth so a user can
/// use the app immediately with a real owning uid, then **link** to a permanent
/// provider (Sign in with Apple / Google / email) to survive reinstall and
/// enable multi-device. Recovery limitations of an unlinked anonymous account
/// are surfaced to the user in Settings — biometric/PIN alone can never restore
/// cloud ownership.
class AuthService {
  AuthService(this._auth);
  final FirebaseAuth _auth;

  User? get currentUser => _auth.currentUser;
  String? get uid => _auth.currentUser?.uid;
  bool get isAnonymous => _auth.currentUser?.isAnonymous ?? true;

  Stream<User?> authStateChanges() => _auth.authStateChanges();

  /// Ensures there is a signed-in identity, creating an anonymous one if none
  /// exists. Safe to call on every launch.
  Future<User> ensureSignedIn() async {
    final existing = _auth.currentUser;
    if (existing != null) return existing;
    final cred = await _auth.signInAnonymously();
    if (kDebugMode) debugPrint('[Ledger] anonymous sign-in: ${cred.user?.uid}');
    return cred.user!;
  }

  /// Links the current anonymous account to a permanent Google credential,
  /// preserving all data owned by the anonymous uid.
  Future<UserCredential> linkWithCredential(AuthCredential credential) {
    final user = _auth.currentUser;
    if (user == null) return _auth.signInWithCredential(credential);
    return user.linkWithCredential(credential);
  }

  /// Re-authentication gate for destructive actions (delete all data). Returns
  /// true if the user is verified. Anonymous users are considered present but
  /// callers should still require the local PIN/biometric.
  Future<bool> reauthenticate(AuthCredential credential) async {
    final user = _auth.currentUser;
    if (user == null) return false;
    try {
      await user.reauthenticateWithCredential(credential);
      return true;
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) debugPrint('[Ledger] reauth failed: ${e.code}');
      return false;
    }
  }

  Future<void> signOut() => _auth.signOut();
}
