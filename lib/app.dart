import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'data/app_settings.dart';
import 'features/app_lock/lock_controller.dart' as app_lock;
import 'routing/app_router.dart';

/// Root application widget.
///
/// Owns two pieces of app-level wiring:
/// - **Theme**: maps the persisted Appearance setting (System/Light/Dark) to
///   [ThemeMode] and keeps the [AppColors] token layer in sync with the
///   effective brightness so every screen renders from the right tokens.
/// - **App lock**: bridges the lock controller's state into the router's
///   `refreshListenable` so flipping to locked immediately redirects to
///   `/lock` (and unlocking restores the previous location).
class LedgerApp extends ConsumerStatefulWidget {
  const LedgerApp({super.key});

  @override
  ConsumerState<LedgerApp> createState() => _LedgerAppState();
}

class _LedgerAppState extends ConsumerState<LedgerApp>
    with WidgetsBindingObserver {
  final _routerRefresh = _RouterRefresh();
  late final _router = buildRouter(
    isLocked: () => ref.read(app_lock.lockControllerProvider).locked,
    refreshListenable: _routerRefresh,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _routerRefresh.dispose();
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    // Re-resolve the token layer when the OS switches light/dark.
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // Keep the router in sync with the lock state.
    ref.listen<app_lock.LockState>(app_lock.lockControllerProvider,
        (previous, next) {
      if (previous?.locked != next.locked) _routerRefresh.pulse();
    });

    final appearance =
        ref.watch(appSettingsProvider.select((s) => s.appearance));
    final themeMode = switch (appearance) {
      'Light' => ThemeMode.light,
      'Dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    final effectiveBrightness = switch (themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
    };
    AppColors.brightness = effectiveBrightness;

    return MaterialApp.router(
      title: 'Ledger',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      routerConfig: _router,
      // Screens read colours from the static token layer rather than
      // Theme.of, so force a full rebuild when the effective mode changes.
      builder: (context, child) => KeyedSubtree(
        key: ValueKey(effectiveBrightness),
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}

/// Tiny [ChangeNotifier] bridge: the router listens to it, the app pulses it
/// whenever the lock state changes.
class _RouterRefresh extends ChangeNotifier {
  void pulse() => notifyListeners();
}
