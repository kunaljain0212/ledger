import 'pin_service.dart';

/// Device-local app-lock preferences kept next to the PIN verifier in secure
/// storage. These are **not** synced: app lock is an on-device layer, entirely
/// separate from the Firebase cloud identity.
class AppLockPrefs {
  AppLockPrefs([SecureStore? storage]) : _storage = storage ?? KeychainStore();

  final SecureStore _storage;

  static const _kBiometricsEnabled = 'app_lock_biometrics_enabled';

  /// Whether biometric unlock is enabled. Defaults to true (matches the
  /// long-standing behaviour of offering Face ID/Touch ID when enrolled).
  Future<bool> biometricsEnabled() async {
    try {
      return (await _storage.read(_kBiometricsEnabled)) != '0';
    } catch (_) {
      // Secure storage unavailable (e.g. widget tests) — use the default.
      return true;
    }
  }

  Future<void> setBiometricsEnabled(bool enabled) async {
    try {
      await _storage.write(_kBiometricsEnabled, enabled ? '1' : '0');
    } catch (_) {
      // Best-effort; the toggle simply won't persist without secure storage.
    }
  }
}
