import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'google_auth.dart';

/// Firebase identity — answers "which cloud user owns this data". This is a
/// **separate layer** from the on-device app lock (biometric/PIN), which only
/// answers "may the person holding this device open the app".
///
/// Identity strategy: new users sign in with Google or email+password during
/// onboarding, so the ledger is owned by a permanent uid from the first entry
/// and comes back after a reinstall. Installs from before onboarding may still
/// hold an **anonymous** uid; those keep working and can **link** a provider
/// from the Account screen (same uid, data preserved). Biometric/PIN alone can
/// never restore cloud ownership.
///
/// Sign in with Apple is intentionally absent: the app is sideloaded with a
/// free Apple ID, which cannot carry the Sign in with Apple entitlement.
///
/// Android uses native Google sign-in and exchanges the ID token for a
/// Firebase credential. Other platforms retain the provider web flow.
class AuthService {
  AuthService(this._auth, {Future<AuthCredential> Function()? googleCredential})
      : _googleCredential = googleCredential ?? nativeGoogleCredential;
  final FirebaseAuth _auth;
  final Future<AuthCredential> Function() _googleCredential;

  bool get _nativeGoogle =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  User? get currentUser => _auth.currentUser;
  String? get uid => _auth.currentUser?.uid;
  bool get isAnonymous => _auth.currentUser?.isAnonymous ?? true;

  Stream<User?> authStateChanges() => _auth.authStateChanges();

  /// Like [authStateChanges] but also fires on profile changes — notably when
  /// an anonymous user links a provider (same uid, new providerData).
  Stream<User?> userChanges() => _auth.userChanges();

  /// Links the current (anonymous) account to a Google identity via the
  /// platform sign-in flow, preserving all data owned by the current uid.
  ///
  /// Throws [FirebaseAuthException] with `credential-already-in-use` when that
  /// Google account already owns another Firebase user — the caller should
  /// then offer [signInWithGoogle] instead.
  Future<UserCredential> linkWithGoogle() async {
    if (_nativeGoogle) {
      final credential = await _googleCredential();
      return linkWithCredential(credential);
    }
    final user = _auth.currentUser;
    final provider = GoogleAuthProvider();
    if (user == null) return _auth.signInWithProvider(provider);
    return user.linkWithProvider(provider);
  }

  /// Signs in with an existing Google-owned account, replacing the current
  /// identity (the anonymous uid's data stays behind under the old uid).
  Future<UserCredential> signInWithGoogle() async {
    if (_nativeGoogle) {
      return _auth.signInWithCredential(await _googleCredential());
    }
    return _auth.signInWithProvider(GoogleAuthProvider());
  }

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

  /// Creates a new email+password account. Throws `email-already-in-use` when
  /// the email already owns an account (the caller offers log-in instead).
  Future<UserCredential> registerWithEmail(String email, String password) =>
      _auth.createUserWithEmailAndPassword(email: email, password: password);

  Future<void> sendPasswordReset(String email) =>
      _auth.sendPasswordResetEmail(email: email);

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

  /// Signs out. The router then returns to the welcome screen; the ledger
  /// stays in the cloud under the account's uid.
  Future<void> signOut() => _auth.signOut();
}

/// Human copy for [FirebaseAuthException] codes surfaced by sign-in screens.
String describeAuthError(FirebaseAuthException e) {
  switch (e.code) {
    case 'invalid-email':
      return 'That email address doesn\'t look right.';
    case 'weak-password':
      return 'That password is too weak — use at least 6 characters.';
    case 'wrong-password':
    case 'invalid-credential':
    case 'INVALID_LOGIN_CREDENTIALS':
      return 'Email or password is incorrect.';
    case 'user-not-found':
      return 'No account exists for that email.';
    case 'email-already-in-use':
      return 'An account already exists for that email. Log in instead.';
    case 'account-exists-with-different-credential':
      return 'That email already signs in another way. Log in with email and '
          'password instead.';
    case 'user-disabled':
      return 'That account has been disabled.';
    case 'user-token-expired':
    case 'requires-recent-login':
      return 'Your session expired. Please sign in again.';
    case 'too-many-requests':
      return 'Too many attempts — try again in a little while.';
    case 'network-request-failed':
      return 'No connection — check your network and try again.';
    case 'google-client-configuration':
      return 'Google sign-in is not configured for this app build. '
          'Please contact Ledger support (google-client-configuration).';
    case 'google-provider-unavailable':
      return 'Google sign-in is unavailable on this device. Update Google Play '
          'services and check that a Google account is added in Android Settings.';
    case 'google-interrupted':
      return 'Google sign-in was interrupted. Keep Ledger open and try again.';
    case 'google-canceled':
      return 'Google sign-in was cancelled or could not open. Try again; if it '
          'keeps happening, contact Ledger support (google-canceled).';
    case 'google-missing-token':
      return 'Google did not return a sign-in token. Please try again '
          '(google-missing-token).';
    case 'google-unknown':
      return 'Google sign-in failed. Check your connection and update Google '
          'Play services, then try again (google-unknown).';
    case 'unknown':
    case 'internal-error':
      return 'Sign-in could not finish. Check your connection and try again. '
          'If it continues, contact Ledger support (${e.code}).';
    case 'web-context-canceled':
    case 'web-context-cancelled':
    case 'user-cancelled':
    case 'canceled':
      return 'Sign-in was cancelled.';
    case 'operation-not-allowed':
      return 'This sign-in method isn\'t enabled for the app yet.';
    default:
      return 'Sign-in failed (${e.code}). Please try again.';
  }
}

/// Codes meaning the user backed out of the provider sheet — not an error.
bool isAuthCancel(FirebaseAuthException e) => const {
      'web-context-canceled',
      'web-context-cancelled',
      'user-cancelled',
      'canceled',
    }.contains(e.code);
