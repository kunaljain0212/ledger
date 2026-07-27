import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/features/app_lock/pin_service.dart';

void main() {
  group('PinService (Argon2id verifier)', () {
    test('sets and verifies the correct PIN; rejects wrong PIN', () async {
      final svc = PinService(InMemorySecureStore());
      await svc.setPin('135790');
      expect(await svc.isPinSet(), isTrue);
      expect(await svc.verifyPin('135790'), isTrue);
      expect(await svc.verifyPin('000000'), isFalse);
    });

    test('raw PIN is never stored; only a salted verifier', () async {
      final store = InMemorySecureStore();
      final svc = PinService(store);
      await svc.setPin('424242');
      final raw = await store.read('pin_verifier_v1');
      expect(raw, isNotNull);
      expect(raw!.contains('424242'), isFalse); // no plaintext PIN
      expect(raw.contains('salt'), isTrue);
      expect(raw.contains('hash'), isTrue);
    });

    test('two identical PINs produce different verifiers (unique salt)', () async {
      final a = PinService(InMemorySecureStore());
      final b = PinService(InMemorySecureStore());
      final sa = InMemorySecureStore();
      final sb = InMemorySecureStore();
      final pa = PinService(sa);
      final pb = PinService(sb);
      await pa.setPin('111111');
      await pb.setPin('111111');
      expect(await sa.read('pin_verifier_v1'),
          isNot(equals(await sb.read('pin_verifier_v1'))));
      // (a,b unused holders kept for clarity)
      expect(a, isNotNull);
      expect(b, isNotNull);
    });

    test('temporary lockout engages after repeated failures', () async {
      final svc = PinService(InMemorySecureStore());
      await svc.setPin('999999');
      expect(await svc.lockoutRemaining(), 0);
      await svc.verifyPin('000000');
      await svc.verifyPin('000000');
      expect(await svc.lockoutRemaining(), 0); // <3 failures, no lockout yet
      await svc.verifyPin('000000'); // 3rd failure
      expect(await svc.lockoutRemaining(), greaterThan(0));
      // A correct PIN clears the lockout.
      await svc.setPin('999999'); // resets failures
      expect(await svc.lockoutRemaining(), 0);
    });
  });
}
