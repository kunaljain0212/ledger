import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_settings.dart';
import 'app_lock_prefs.dart';
import 'biometric_service.dart';
import 'pin_service.dart';

final pinServiceProvider = Provider<PinService>((_) => PinService());
final biometricServiceProvider = Provider<BiometricService>((_) => BiometricService());
final appLockPrefsProvider = Provider<AppLockPrefs>((_) => AppLockPrefs());

/// Whether the app is currently locked. Backed by the app lifecycle: the app
/// re-locks after being backgrounded longer than the "Lock after" setting and
/// unlocks only after biometric/PIN. The router's redirect consumes this state
/// (see `app_router.dart`), so a flip to locked navigates to `/lock` and the
/// intended location is restored after unlock.
final lockControllerProvider =
    NotifierProvider<LockController, LockState>(LockController.new);

/// Human-readable summary of the app-lock configuration for the More screen:
/// "Off", "PIN", "Face ID", "PIN + Face ID", … Invalidate after changing the
/// configuration in the App lock settings screen.
final appLockStatusProvider = FutureProvider.autoDispose<String>((ref) async {
  final pinSet = await ref.watch(pinServiceProvider).isPinSet();
  final bio = ref.watch(biometricServiceProvider);
  final bioOn = await ref.watch(appLockPrefsProvider).biometricsEnabled() &&
      await bio.isAvailable() &&
      await bio.hasEnrolled();
  final label = bioOn ? await bio.label() : null;
  if (pinSet && label != null) return 'PIN + $label';
  if (pinSet) return 'PIN';
  if (label != null) return label;
  return 'Off';
});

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
  /// When the app last left the foreground (null while foregrounded).
  DateTime? _backgroundedAt;

  /// Whether any lock (PIN or enabled+enrolled biometric) is configured.
  /// Cached so the lifecycle handler can decide synchronously; refreshed on
  /// build, on unlock, and by the App lock settings screen after changes.
  bool _lockConfigured = false;

  @override
  LockState build() {
    WidgetsBinding.instance.addObserver(this);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(this));
    refreshLockConfigured();
    // Cold start is always locked; the lock screen itself admits immediately
    // when no PIN/biometric is configured.
    return const LockState(locked: true);
  }

  /// Re-reads whether a lock is configured. Call after changing PIN or the
  /// biometric toggle so background re-locking matches the new configuration.
  Future<void> refreshLockConfigured() async {
    final pinSet = await ref.read(pinServiceProvider).isPinSet();
    var configured = pinSet;
    if (!configured) {
      final bio = ref.read(biometricServiceProvider);
      configured = await ref.read(appLockPrefsProvider).biometricsEnabled() &&
          await bio.isAvailable() &&
          await bio.hasEnrolled();
    }
    _lockConfigured = configured;
  }

  @override
  // ignore: avoid_renaming_method_parameters
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    switch (lifecycle) {
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        // Record when the app left the foreground; re-lock is decided on
        // resume against the "Lock after" setting.
        _backgroundedAt ??= DateTime.now();
      case AppLifecycleState.resumed:
        final away = _backgroundedAt;
        _backgroundedAt = null;
        if (away == null || state.locked || !_lockConfigured) return;
        final threshold =
            lockAfterDuration(ref.read(appSettingsProvider).lockAfter);
        if (DateTime.now().difference(away) >= threshold) lock();
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  void unlock() {
    state = const LockState(locked: false);
    _backgroundedAt = null;
    // Configuration may have changed while locked (e.g. first PIN set).
    refreshLockConfigured();
  }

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
