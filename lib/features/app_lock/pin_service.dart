import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Minimal key-value store the [PinService] depends on, so the crypto/lockout
/// logic can be unit-tested with an in-memory store instead of the platform
/// keychain.
abstract interface class SecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Default [SecureStore] backed by the platform keychain/keystore.
class KeychainStore implements SecureStore {
  KeychainStore([FlutterSecureStorage? s])
      : _s = s ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              iOptions: IOSOptions(
                  accessibility: KeychainAccessibility.first_unlock_this_device),
            );
  final FlutterSecureStorage _s;

  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

/// In-memory [SecureStore] for tests.
class InMemorySecureStore implements SecureStore {
  final Map<String, String> _m = {};
  @override
  Future<String?> read(String key) async => _m[key];
  @override
  Future<void> write(String key, String value) async => _m[key] = value;
  @override
  Future<void> delete(String key) async => _m.remove(key);
}

/// Stores and verifies the app PIN. The raw PIN is **never** persisted — only a
/// securely derived verifier (Argon2id) with a unique random salt and versioned
/// parameters, kept in platform-protected secure storage (iOS Keychain /
/// Android Keystore-backed). See ADR-0007.
///
/// Nothing here is a Firebase credential; this is the on-device access gate,
/// entirely separate from cloud identity.
class PinService {
  PinService([SecureStore? storage]) : _storage = storage ?? KeychainStore();

  final SecureStore _storage;

  static const _kVerifier = 'pin_verifier_v1';
  static const _kFailCount = 'pin_fail_count';
  static const _kLockUntil = 'pin_lock_until_epoch';

  // Mobile-appropriate Argon2id work factor (versioned for future migration).
  static final _argon = Argon2id(
    memory: 19456, // 19 MiB
    iterations: 2,
    parallelism: 1,
    hashLength: 32,
  );

  Future<bool> isPinSet() async {
    try {
      return (await _storage.read(_kVerifier)) != null;
    } catch (_) {
      // Secure storage unavailable (e.g. widget tests) — treat as no PIN.
      return false;
    }
  }

  /// Derives and stores a verifier for [pin]. Overwrites any existing PIN.
  Future<void> setPin(String pin) async {
    final salt = _randomBytes(16);
    final hash = await _derive(pin, salt);
    final record = jsonEncode({
      'v': 1,
      'salt': base64Encode(salt),
      'hash': base64Encode(hash),
    });
    await _storage.write(_kVerifier, record);
    await _resetFailures();
  }

  /// Constant-time verification of [pin] against the stored verifier.
  Future<bool> verifyPin(String pin) async {
    final raw = await _storage.read(_kVerifier);
    if (raw == null) return false;
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final salt = base64Decode(map['salt'] as String);
    final expected = base64Decode(map['hash'] as String);
    final actual = await _derive(pin, salt);
    final ok = _constantTimeEquals(expected, actual);
    if (ok) {
      await _resetFailures();
    } else {
      await _recordFailure();
    }
    return ok;
  }

  /// Seconds remaining in the current lockout (0 if not locked).
  Future<int> lockoutRemaining() async {
    final until = int.tryParse(await _storage.read(_kLockUntil) ?? '') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return until > now ? until - now : 0;
  }

  Future<int> failureCount() async =>
      int.tryParse(await _storage.read(_kFailCount) ?? '0') ?? 0;

  Future<void> clear() async {
    await _storage.delete(_kVerifier);
    await _resetFailures();
  }

  // ── internals ───────────────────────────────────────────────────────────

  Future<Uint8List> _derive(String pin, List<int> salt) async {
    final key = await _argon.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: salt,
    );
    return Uint8List.fromList(await key.extractBytes());
  }

  Future<void> _recordFailure() async {
    final n = (await failureCount()) + 1;
    await _storage.write(_kFailCount, '$n');
    // Temporary lockout after 3 failures, doubling each round (30s, 60s, …).
    if (n >= 3) {
      final rounds = n - 2;
      final seconds = 30 * (1 << (rounds - 1));
      final until = DateTime.now().millisecondsSinceEpoch ~/ 1000 + seconds;
      await _storage.write(_kLockUntil, '$until');
    }
  }

  Future<void> _resetFailures() async {
    await _storage.delete(_kFailCount);
    await _storage.delete(_kLockUntil);
  }

  static Uint8List _randomBytes(int n) {
    // AesGcm secretKey generation gives us CSPRNG bytes without dart:math.
    final list = Uint8List(n);
    final rng = SecretKeyData.random(length: n).bytes;
    for (var i = 0; i < n; i++) {
      list[i] = rng[i];
    }
    return list;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
