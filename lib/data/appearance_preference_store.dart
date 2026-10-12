import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const Set<String> kAppearanceOptions = {'System', 'Light', 'Dark'};

abstract interface class AppearancePreferenceStore {
  Future<String?> read(String uid);
  Future<void> write(String uid, String appearance);
}

/// Account-scoped bootstrap cache for the non-sensitive appearance setting.
/// Firestore remains authoritative; this avoids rendering the system theme
/// while the user's settings document is still loading.
class PlatformAppearancePreferenceStore implements AppearancePreferenceStore {
  PlatformAppearancePreferenceStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;

  String _key(String uid) => 'ledger.appearance.v1.$uid';

  @override
  Future<String?> read(String uid) async {
    try {
      final value = await _storage.read(key: _key(uid));
      return kAppearanceOptions.contains(value) ? value : null;
    } catch (_) {
      // Firestore will still reconcile the setting after startup.
      return null;
    }
  }

  @override
  Future<void> write(String uid, String appearance) {
    if (!kAppearanceOptions.contains(appearance)) {
      throw ArgumentError.value(appearance, 'appearance');
    }
    return _writeBestEffort(uid, appearance);
  }

  Future<void> _writeBestEffort(String uid, String appearance) async {
    try {
      await _storage.write(key: _key(uid), value: appearance);
    } catch (_) {
      // The cache is an optimization; Firestore persistence must still work.
    }
  }
}

class MemoryAppearancePreferenceStore implements AppearancePreferenceStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String uid) async => values[uid];

  @override
  Future<void> write(String uid, String appearance) async {
    if (!kAppearanceOptions.contains(appearance)) {
      throw ArgumentError.value(appearance, 'appearance');
    }
    values[uid] = appearance;
  }
}
