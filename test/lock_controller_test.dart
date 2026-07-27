import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/data/app_settings.dart';
import 'package:ledger/features/app_lock/lock_controller.dart';
import 'package:ledger/features/app_lock/pin_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(ProviderContainer, LockController)> makeUnlocked({
    String lockAfter = 'Immediately',
    bool pinSet = true,
  }) async {
    final pinService = PinService(InMemorySecureStore());
    if (pinSet) await pinService.setPin('123456');
    final container = ProviderContainer(overrides: [
      pinServiceProvider.overrideWithValue(pinService),
    ]);
    addTearDown(container.dispose);
    container
        .read(appSettingsProvider.notifier)
        .update(const AppSettings().copyWith(lockAfter: lockAfter));
    final controller = container.read(lockControllerProvider.notifier);
    expect(container.read(lockControllerProvider).locked, isTrue,
        reason: 'cold start is locked');
    controller.unlock();
    await controller.refreshLockConfigured();
    expect(container.read(lockControllerProvider).locked, isFalse);
    return (container, controller);
  }

  test('re-locks on resume after backgrounding with Immediately', () async {
    final (container, controller) = await makeUnlocked();
    controller.didChangeAppLifecycleState(AppLifecycleState.paused);
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(container.read(lockControllerProvider).locked, isTrue);
  });

  test('hidden also counts as leaving the foreground', () async {
    final (container, controller) = await makeUnlocked();
    controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(container.read(lockControllerProvider).locked, isTrue);
  });

  test('does not re-lock within the Lock after window', () async {
    final (container, controller) =
        await makeUnlocked(lockAfter: 'After 5 minutes');
    controller.didChangeAppLifecycleState(AppLifecycleState.paused);
    // Resumed almost immediately — well inside the 5 minute window.
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(container.read(lockControllerProvider).locked, isFalse);
  });

  test('does not re-lock when no lock is configured', () async {
    final (container, controller) = await makeUnlocked(pinSet: false);
    controller.didChangeAppLifecycleState(AppLifecycleState.paused);
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(container.read(lockControllerProvider).locked, isFalse);
  });

  test('inactive alone never locks', () async {
    final (container, controller) = await makeUnlocked();
    controller.didChangeAppLifecycleState(AppLifecycleState.inactive);
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(container.read(lockControllerProvider).locked, isFalse);
  });

  test('tryPin unlocks with the correct PIN', () async {
    final (container, controller) = await makeUnlocked();
    controller.lock();
    expect(await controller.tryPin('000000'), isFalse);
    expect(container.read(lockControllerProvider).locked, isTrue);
    expect(await controller.tryPin('123456'), isTrue);
    expect(container.read(lockControllerProvider).locked, isFalse);
  });
}
