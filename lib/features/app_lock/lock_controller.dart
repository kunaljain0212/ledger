import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'biometric_service.dart';
import 'pin_service.dart';

final pinServiceProvider = Provider<PinService>((_) => PinService());
final biometricServiceProvider = Provider<BiometricService>((_) => BiometricService());

/// Whether the app is currently locked. Backed by the app lifecycle: the app
/// re-locks when backgrounded (privacy) and unlocks only after biometric/PIN.
final lockControllerProvider =
    NotifierProvider<LockController, LockState>(LockController.new);

class LockState {
  const LockState({required this.locked, this.lockoutSeconds = 0});
  final bool locked;
  final int lockoutSeconds;

  LockState copyWith({bool? locked, int? lockoutSeconds}) => LockState(
        locked: locked ?? this.locked,
        lockoutSeconds: lockoutSeconds ?? this.lockoutSeconds,
      );
}

class LockController extends Notifier<LockState> with WidgetsBindingObserver {
  @override
  LockState build() {
    WidgetsBinding.instance.addObserver(this);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(this));
    return const LockState(locked: true);
  }

  @override
  // ignore: avoid_renaming_method_parameters
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    // Re-lock when the app leaves the foreground (configurable delay is a
    // follow-up; immediate lock is the safe default).
    if (lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.hidden) {
      state = const LockState(locked: true);
    }
  }

  void unlock() => state = const LockState(locked: false);
  void lock() => state = const LockState(locked: true);

  Future<bool> tryBiometric() async {
    final ok = await ref.read(biometricServiceProvider).authenticate();
    if (ok) unlock();
    return ok;
  }

  /// Verifies a PIN, honouring any active lockout. Returns true on success.
  Future<bool> tryPin(String pin) async {
    final pinSvc = ref.read(pinServiceProvider);
    final remaining = await pinSvc.lockoutRemaining();
    if (remaining > 0) {
      state = state.copyWith(lockoutSeconds: remaining);
      return false;
    }
    final ok = await pinSvc.verifyPin(pin);
    if (ok) {
      unlock();
    } else {
      state = state.copyWith(lockoutSeconds: await pinSvc.lockoutRemaining());
    }
    return ok;
  }
}
