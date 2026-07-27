import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../features/accounts/account_detail_screen.dart';
import '../features/accounts/balance_update_screen.dart';
import '../features/accounts/edit_account_screen.dart';
import '../features/app_lock/lock_screen.dart';
import '../features/app_lock/set_pin_screen.dart';
import '../features/credit_cards/card_detail_screen.dart';
import '../features/credit_cards/statement_detail_screen.dart';
import '../features/credit_cards/statements_screen.dart';
import '../features/more/edge_cases_screen.dart';
import '../features/more/more_screen.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/recurring/edit_recurring_screen.dart';
import '../features/recurring/recurring_screen.dart';
import '../domain/models/recurring_rule.dart';
import '../features/shell/app_shell.dart';
import '../features/tags/tags_screen.dart';
import '../features/transactions/add_transaction_screen.dart';
import '../features/transactions/transaction_detail_screen.dart';

/// Declarative routing. The lock screen is the entry point; once unlocked the
/// app shell hosts the four tabs. Detail screens are pushed on top; the
/// amount-first Add and Balance flows are full-screen modal routes.
///
/// `--dart-define=START=<route>` overrides the entry point for debug
/// screenshots (e.g. `START=/` bypasses the lock and lands on Home).
const _startOverride = String.fromEnvironment('START', defaultValue: '/lock');

GoRouter buildRouter() {
  return GoRouter(
    initialLocation: _startOverride,
    routes: [
      GoRoute(
        path: '/lock',
        pageBuilder: (context, state) => NoTransitionPage(
          child: LockScreen(onUnlock: () => context.go('/')),
        ),
      ),
      GoRoute(path: '/', builder: (context, state) => const AppShell()),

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
      GoRoute(path: '/states', builder: (context, state) => const EdgeCasesScreen()),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) => OnboardingScreen(onDone: () => context.go('/')),
      ),
    ],
  );
}
