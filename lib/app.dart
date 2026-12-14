import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:home_widget/home_widget.dart';

import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'data/app_settings.dart';
import 'data/firestore/firebase_providers.dart';
import 'domain/recurrence.dart';
import 'features/onboarding/onboarding_gate.dart';
import 'features/app_lock/lock_controller.dart' as app_lock;
import 'features/app_lock/lock_screen.dart';
import 'routing/app_router.dart';

/// `--dart-define=START=<route>` (debug screenshots) also bypasses the lock
/// overlay so captures land directly on the requested screen.
const _lockBypassed =
    String.fromEnvironment('START', defaultValue: '/') != '/';

/// Root application widget.
///
/// Owns two pieces of app-level wiring:
/// - **Theme**: maps the persisted Appearance setting (System/Light/Dark) to
///   [ThemeMode] and keeps the [AppColors] token layer in sync with the
///   effective brightness so every screen renders from the right tokens.
/// - **App lock**: renders the lock screen as an opaque overlay ABOVE the
///   router whenever the controller is locked. Locking never navigates, so
///   the selected tab and any pushed screens survive a background →
///   re-lock → unlock cycle intact.
class LedgerApp extends ConsumerStatefulWidget {
  const LedgerApp({super.key});

  @override
  ConsumerState<LedgerApp> createState() => _LedgerAppState();
}

class _LedgerAppState extends ConsumerState<LedgerApp>
    with WidgetsBindingObserver {
  /// Mirrors [onboardingStageProvider] so the router re-runs its redirect.
  late final _stage = ValueNotifier(ref.read(onboardingStageProvider));
  late final _router =
      buildRouter(stage: () => _stage.value, refresh: _stage);

  /// The calendar day the last catch-up ran for. Seeded to today so the
  /// cold-start catch-up (run once by [ledgerSyncProvider]) isn't duplicated;
  /// a later resume only re-runs once the day has actually rolled over.
  DateTime _lastCatchupDay = recurrenceToday();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(onboardingStageProvider, (_, next) => _stage.value = next);
    // Signing out or switching accounts must not leave the previous user's
    // data or preferences on screen while the new identity's streams start.
    ref.listenManual(authUidProvider, (prev, next) {
      if (prev != null && prev != next) resetSessionState(ref);
    });
    // Home-screen widget taps arrive as a Uri (e.g. homeWidget://voice) — both
    // on cold launch and while running. Route them into the app.
    HomeWidget.initiallyLaunchedFromHomeWidget().then(_onWidgetLaunch);
    HomeWidget.widgetClicked.listen(_onWidgetLaunch);
  }

  void _onWidgetLaunch(Uri? uri) {
    if (uri == null || !mounted) return;
    if ('${uri.host}${uri.path}'.contains('voice')) _router.push('/voice');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stage.dispose();
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    // Re-resolve the token layer when the OS switches light/dark.
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The client-side catch-up ([ledgerSyncProvider]) fires once per cold start
    // and never again while the app lives, so a running/backgrounded app misses
    // the midnight rollover — a rule due "today" never generates until the next
    // full restart. On resume, if the calendar day has advanced, run catch-up
    // again. Idempotent (deterministic occurrence ids skip anything already
    // generated), so a redundant call is harmless.
    if (state != AppLifecycleState.resumed) return;
    final today = recurrenceToday();
    if (today == _lastCatchupDay) return;
    _lastCatchupDay = today;
    ref.read(catchupRunnerProvider).run();
  }

  @override
  Widget build(BuildContext context) {
    final appearance =
        ref.watch(appSettingsProvider.select((s) => s.appearance));
    // Amount-entry prefixes read the ledger currency statically; rebuild the
    // tree when it changes (only possible while the ledger is empty).
    final currency = ref.watch(appSettingsProvider.select((s) => s.currency));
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
      builder: (context, child) {
        final locked =
            ref.watch(app_lock.lockControllerProvider.select((s) => s.locked));
        return KeyedSubtree(
          key: ValueKey((effectiveBrightness, currency)),
          // The lock renders as an opaque overlay above the navigator, so
          // locking/unlocking never disturbs navigation state. The navigator
          // stays mounted (and hidden) underneath; it also means the OS
          // app-switcher snapshot shows the lock, not balances.
          child: Stack(children: [
            child ?? const SizedBox.shrink(),
            if (locked && !_lockBypassed)
              LockScreen(onUnlock: () {
                // Unlocking flips the controller state, which hides this
                // overlay; nothing to navigate.
              }),
          ]),
        );
      },
    );
  }
}
