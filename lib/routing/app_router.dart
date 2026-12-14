import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/accounts/account_detail_screen.dart';
import '../features/accounts/balance_update_screen.dart';
import '../features/accounts/edit_account_screen.dart';
import '../features/app_lock/app_lock_settings_screen.dart';
import '../features/app_lock/set_pin_screen.dart';
import '../features/auth/account_screen.dart';
import '../features/credit_cards/card_detail_screen.dart';
import '../features/credit_cards/statement_detail_screen.dart';
import '../features/credit_cards/statements_screen.dart';
import '../features/friends/add_shared_expense_screen.dart';
import '../features/friends/friend_detail_screen.dart';
import '../features/friends/friends_screen.dart';
import '../features/more/edge_cases_screen.dart';
import '../features/more/more_screen.dart';
import '../features/onboarding/onboarding_gate.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/onboarding/setup_screen.dart';
import '../features/onboarding/sign_in_screen.dart';
import '../features/onboarding/welcome_screen.dart';
import '../features/recurring/edit_recurring_screen.dart';
import '../features/recurring/recurring_screen.dart';
import '../domain/models/recurring_rule.dart';
import '../features/shell/app_shell.dart';
import '../features/tags/tags_screen.dart';
import '../features/transactions/add_transaction_screen.dart';
import '../features/transactions/transaction_detail_screen.dart';
import '../features/transactions/voice_capture_screen.dart';

/// Declarative routing. The app shell (four tabs) is the root; detail screens
/// are pushed on top and the amount-first Add and Balance flows are
/// full-screen modal routes.
///
/// The app lock is NOT a route: it renders as an opaque overlay above the
/// whole navigator (see `app.dart`), so locking and unlocking never disturb
/// navigation state — the selected tab and any pushed screens survive a
/// background → re-lock → unlock cycle intact.
///
/// `--dart-define=START=<route>` overrides the entry point for debug
/// screenshots (e.g. `START=/more` lands on More).
const _startOverride = String.fromEnvironment('START', defaultValue: '/');

/// Builds the app router. [stage] reports the onboarding gate (see
/// [onboardingRedirect]); [refresh] fires when it changes. The debug START
/// override bypasses the gate.
GoRouter buildRouter({OnboardingStage Function()? stage, Listenable? refresh}) {
  return GoRouter(
    initialLocation: _startOverride,
    refreshListenable: refresh,
    redirect: (context, state) => stage == null || _startOverride != '/'
        ? null
        : onboardingRedirect(stage(), state.matchedLocation),
    // OAuth redirects (Google sign-in web flow) re-enter the app as deep links
    // with an external scheme (com.googleusercontent.apps.… / app-1-…). They
    // are consumed by the Firebase Auth SDK, but the platform also forwards
    // them here, where no route matches. Swallow them silently — the user
    // stays exactly where they were — and only fall back to Home for genuinely
    // broken in-app locations.
    onException: (context, state, router) {
      if (!state.uri.hasScheme) router.go('/');
    },
    routes: [
      GoRoute(path: '/', builder: (context, state) => const AppShell()),

      // Onboarding: welcome → sign in → setup (currency). Gated by redirect.
      GoRoute(path: '/splash', builder: (context, state) => const SplashScreen()),
      GoRoute(path: '/welcome', builder: (context, state) => const WelcomeScreen()),
      GoRoute(
        path: '/sign-in',
        builder: (context, state) =>
            SignInScreen(createAccount: state.extra as bool? ?? true),
      ),
      GoRoute(path: '/setup', builder: (context, state) => const SetupScreen()),
      GoRoute(
        path: '/account',
        builder: (context, state) => const AccountScreen(),
      ),
      GoRoute(
        path: '/app-lock',
        builder: (context, state) => const AppLockSettingsScreen(),
      ),

      GoRoute(
        path: '/set-passcode',
        pageBuilder: (context, state) => const MaterialPage(
          fullscreenDialog: true,
          child: SetPinScreen(),
        ),
      ),

      // Modal flows.
      GoRoute(
        path: '/add',
        pageBuilder: (context, state) => MaterialPage(
          fullscreenDialog: true,
          child: AddTransactionScreen(
            onClose: () => context.pop(),
            args: state.extra as AddTransactionArgs?,
          ),
        ),
      ),
      GoRoute(
        path: '/voice',
        pageBuilder: (context, state) => const MaterialPage(
          fullscreenDialog: true,
          child: VoiceCaptureScreen(),
        ),
      ),
      GoRoute(
        path: '/balance',
        pageBuilder: (context, state) => MaterialPage(
          fullscreenDialog: true,
          child: BalanceUpdateScreen(subAccountId: state.extra as String?),
        ),
      ),

      // Detail screens.
      GoRoute(
        path: '/account/:id',
        builder: (context, state) =>
            AccountDetailScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/account/:id/edit',
        builder: (context, state) =>
            EditAccountScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/txn/:id',
        builder: (context, state) =>
            TransactionDetailScreen(txnId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/card',
        builder: (context, state) => CardDetailScreen(accountId: state.extra as String?),
      ),
      GoRoute(
        path: '/statements',
        builder: (context, state) => StatementsScreen(cardAccountId: state.extra as String?),
      ),
      GoRoute(
        path: '/statement',
        builder: (context, state) => StatementDetailScreen(statementId: state.extra as String?),
      ),
      GoRoute(path: '/recurring', builder: (context, state) => const RecurringScreen()),
      GoRoute(
        path: '/recurring/edit',
        builder: (context, state) =>
            EditRecurringScreen(existing: state.extra as RecurringRule?),
      ),
      GoRoute(path: '/tags', builder: (context, state) => const TagsScreen()),
      GoRoute(path: '/more', builder: (context, state) => const MoreScreen()),
      GoRoute(path: '/friends', builder: (context, state) => const FriendsScreen()),
      GoRoute(
        path: '/friends/:id',
        builder: (context, state) =>
            FriendDetailScreen(connectionId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/friends/:id/add-expense',
        builder: (context, state) => AddSharedExpenseScreen(
          connectionId: state.pathParameters['id']!,
          prefill: state.extra as SharedExpensePrefill?,
        ),
      ),
      GoRoute(path: '/states', builder: (context, state) => const EdgeCasesScreen()),
      GoRoute(
        path: '/onboarding',
        // Opened from setup (no stack) it lands on Home; opened from Accounts or
        // the Add screen it returns there.
        builder: (context, state) => OnboardingScreen(
            onDone: () => context.canPop() ? context.pop() : context.go('/')),
      ),
    ],
  );
}
