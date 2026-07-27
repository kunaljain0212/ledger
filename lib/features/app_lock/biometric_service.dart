import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';

/// Wraps the OS biometric prompt (Face ID / Touch ID / Android BiometricPrompt).
/// Biometric enrolment and validation belong to the operating system — the app
/// never collects or stores biometric data; it only receives a pass/fail.
class BiometricService {
  BiometricService([LocalAuthentication? auth])
      : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  /// Whether the device has hardware and the OS supports biometrics.
  Future<bool> isAvailable() async {
    try {
      return await _auth.isDeviceSupported() && await _auth.canCheckBiometrics;
    } catch (e) {
      if (kDebugMode) debugPrint('[Ledger] biometrics check failed: $e');
      return false;
    }
  }

  Future<bool> hasEnrolled() async {
    try {
      return (await _auth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// User-facing name of the enrolled biometric ("Face ID", "Touch ID",
  /// "Fingerprint", or the generic "Biometrics"). Callers should only show it
  /// when [hasEnrolled] is true.
  Future<String> label() async {
    final apple = defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS;
    try {
      final types = await _auth.getAvailableBiometrics();
      if (types.contains(BiometricType.face)) {
        return apple ? 'Face ID' : 'Face unlock';
      }
      if (types.contains(BiometricType.fingerprint)) {
        return apple ? 'Touch ID' : 'Fingerprint';
      }
    } catch (_) {
      // Fall through to the generic label.
    }
    return 'Biometrics';
  }

  /// Prompts for biometric auth. Returns true only on success. On lockout /
  /// not-enrolled / cancel it returns false so the caller can fall back to PIN.
  Future<bool> authenticate({String reason = 'Unlock Ledger to view balances'}) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          biometricOnly: false, // allow device passcode fallback
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[Ledger] biometric auth error: $e');
      return false;
    }
  }
}
