import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Firebase identity — answers "which cloud user owns this data". This is a
/// **separate layer** from the on-device app lock (biometric/PIN), which only
/// answers "may the person holding this device open the app".
///
/// Identity strategy (ADR-0001): start with **anonymous** auth so a user can
/// use the app immediately with a real owning uid, then **link** to a permanent
/// provider (Google / email+password) to survive reinstall and enable
/// multi-device. Recovery limitations of an unlinked anonymous account are
/// surfaced to the user in Settings and on the Account screen — biometric/PIN
/// alone can never restore cloud ownership.
///
/// Sign in with Apple is intentionally absent: the app is sideloaded with a
/// free Apple ID, which cannot carry the Sign in with Apple entitlement.
///
/// Google uses firebase_auth's **provider web flow**
/// ([User.linkWithProvider] / [FirebaseAuth.signInWithProvider]) rather than
/// the google_sign_in package, so no reversed-client-id plist entry is needed —
/// only the Firebase-app-id custom URL scheme in Info.plist.
class AuthService {
  AuthService(this._auth);
  final FirebaseAuth _auth;

  User? get currentUser => _auth.currentUser;
  String? get uid => _auth.currentUser?.uid;
  bool get isAnonymous => _auth.currentUser?.isAnonymous ?? true;

  Stream<User?> authStateChanges() => _auth.authStateChanges();

  /// Like [authStateChanges] but also fires on profile changes — notably when
  /// an anonymous user links a provider (same uid, new providerData).
  Stream<User?> userChanges() => _auth.userChanges();

  /// Ensures there is a signed-in identity, creating an anonymous one if none
  /// exists. Safe to call on every launch.
  Future<User> ensureSignedIn() async {
    final existing = _auth.currentUser;
    if (existing != null) return existing;
    final cred = await _auth.signInAnonymously();
    if (kDebugMode) debugPrint('[Ledger] anonymous sign-in: ${cred.user?.uid}');
    return cred.user!;
  }

  /// Links the current (anonymous) account to a Google identity via the
  /// provider web flow, preserving all data owned by the current uid.
  ///
  /// Throws [FirebaseAuthException] with `credential-already-in-use` when that
  /// Google account already owns another Firebase user — the caller should
  /// then offer [signInWithGoogle] instead.
  Future<UserCredential> linkWithGoogle() {
    final user = _auth.currentUser;
    final provider = GoogleAuthProvider();
    if (user == null) return _auth.signInWithProvider(provider);
    return user.linkWithProvider(provider);
  }

  /// Signs in with an existing Google-owned account, replacing the current
  /// identity (the anonymous uid's data stays behind under the old uid).
  Future<UserCredential> signInWithGoogle() =>
      _auth.signInWithProvider(GoogleAuthProvider());

  /// Links the current (anonymous) account to an email+password credential,
  /// preserving all data owned by the current uid.
  ///
  /// Throws [FirebaseAuthException] with `email-already-in-use` /
  /// `credential-already-in-use` when the email already owns another account.
  Future<UserCredential> linkWithEmail(String email, String password) {
    final credential =
        EmailAuthProvider.credential(email: email, password: password);
    final user = _auth.currentUser;
    if (user == null) return _auth.signInWithCredential(credential);
    return user.linkWithCredential(credential);
  }

  /// Signs in to an existing email+password account, replacing the current
  /// identity (the anonymous uid's data stays behind under the old uid).
  Future<UserCredential> signInWithEmail(String email, String password) =>
      _auth.signInWithEmailAndPassword(email: email, password: password);

  /// Links the current anonymous account to a permanent credential,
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

  /// Signs out, then immediately signs in anonymously again so the app always
  /// has an owning uid. The new anonymous account starts empty (default tags
  /// are seeded; the sample ledger only in debug builds).
  Future<void> signOutToAnonymous() async {
    await _auth.signOut();
    final cred = await _auth.signInAnonymously();
    if (kDebugMode) {
      debugPrint('[Ledger] signed out → fresh anonymous uid: ${cred.user?.uid}');
    }
  }

  Future<void> signOut() => _auth.signOut();
}
