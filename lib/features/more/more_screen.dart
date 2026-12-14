import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/app_settings.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/notification_planner.dart';
import '../../data/notification_service.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../app_lock/lock_controller.dart';
import 'export_data.dart';

/// Real app version via package_info_plus; falls back to a plain name when
/// platform info is unavailable (e.g. widget tests).
final packageInfoProvider = FutureProvider<PackageInfo?>((_) async {
  try {
    return await PackageInfo.fromPlatform();
  } catch (_) {
    return null;
  }
});

/// A single settings row description.
class _Row {
  const _Row(this.label,
      {this.value = '',
      this.sub = '',
      this.onTap,
      this.asyncTap,
      this.muted = false,
      this.loading = false});
  final String label;
  final String value;
  final String sub;
  final VoidCallback? onTap;

  /// Rows whose tap awaits real work (export, permission prompts): the row
  /// spins and refuses further taps until it finishes.
  final Future<void> Function()? asyncTap;

  /// True while [value] isn't known yet — shows a shimmer instead of a
  /// placeholder figure.
  final bool loading;

  /// "Coming soon": rendered visually muted; tapping explains instead of
  /// pretending to work.
  final bool muted;
}

/// The "More" tab: grouped app settings. Every interactive row is live —
/// navigation, a toggle, or a picker that persists to the user's settings doc.
/// Unimplemented preferences are labelled "Coming soon" rather than shown as
/// if they work. Destructive and unused rows (delete-all, import, cloud
/// backup) are intentionally absent: this is a personal single-user app.
/// The Data section holds the live CSV export and the local-notifications
/// toggle.
class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final settings = ref.watch(appSettingsProvider);
    final hidden = ref.watch(hiddenBalanceProvider);
    final notificationsOn = ref.watch(notificationsEnabledProvider);
    final lockAsync = ref.watch(appLockStatusProvider);
    final lockStatus = lockAsync.valueOrNull ?? '';
    final info = ref.watch(packageInfoProvider).valueOrNull;

    // Identity status (watches userChanges so linking updates instantly).
    final userAsync = ref.watch(currentUserProvider);
    final user = userAsync.valueOrNull;
    final linked = user != null && !user.isAnonymous;
    final linkedEmail = user?.email ??
        user?.providerData
            .map((p) => p.email)
            .where((e) => e != null && e.isNotEmpty)
            .firstOrNull;

    final activeRecurring =
        repo.recurringRules.where((r) => r.state == RecurringState.enabled).length;

    void pick(String title, List<String> options, String current, void Function(String) apply) {
      _pickSetting(context, title: title, options: options, current: current, onPick: apply);
    }

    void comingSoon(String what) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: Text('$what isn\'t wired up yet — coming soon.',
              style: AppType.sans(13, color: AppColors.textOnInk)),
          backgroundColor: AppColors.inkCard,
          behavior: SnackBarBehavior.floating,
        ));
    }

    final notifier = ref.read(appSettingsProvider.notifier);
    // One ledger, one currency: without FX, switching after money is recorded
    // would silently relabel every amount.
    final currencyLocked = repo.accounts.isNotEmpty ||
        repo.archivedAccounts.isNotEmpty ||
        repo.transactions.isNotEmpty;

    Future<void> toggleNotifications() async {
      final service = ref.read(notificationServiceProvider);
      final enabled = ref.read(notificationsEnabledProvider.notifier);
      if (notificationsOn) {
        enabled.set(false);
        await service.cancelAll();
        return;
      }
      // Only ask the OS for permission at the moment the user opts in.
      final granted = await service.requestPermission();
      if (!granted) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(SnackBar(
              content: Text(
                  'Notifications are blocked — allow them in system settings first.',
                  style: AppType.sans(13, color: AppColors.textOnInk)),
              backgroundColor: AppColors.inkCard,
              behavior: SnackBarBehavior.floating,
            ));
        }
        return;
      }
      enabled.set(true);
      await service
          .schedule(planLedgerNotifications(ref.read(ledgerRepositoryProvider)));
    }

    final groups = <(String, List<_Row>)>[
      (
        'Account',
        [
          _Row(linked ? 'Backup & sync' : 'Back up your ledger',
              value: linked ? (linkedEmail ?? 'Linked') : 'Not backed up',
              sub: linked
                  ? 'Your data is tied to your signed-in account'
                  : 'Link Google or email so your data survives this device',
              loading: userAsync.isLoading,
              onTap: () => context.push('/account')),
        ],
      ),
      (
        'Ledger',
        [
          _Row('Recurring transactions',
              value: '$activeRecurring active',
              loading: !repo.loaded,
              onTap: () => context.push('/recurring')),
          _Row('Tags',
              value: '${repo.tags.length}',
              loading: !repo.loaded,
              onTap: () => context.push('/tags')),
          _Row('Friends',
              sub: 'Split expenses and settle up',
              onTap: () => context.push('/friends')),
        ],
      ),
      (
        'Preferences',
        [
          // INR-only by design: informational, not a picker.
          _Row('Currency',
              value: currencyLabel(settings.currency),
              sub: currencyLocked
                  ? 'Set for this ledger · no conversion'
                  : settings.currency == 'INR'
                      ? 'Indian grouping · 1,24,500'
                      : 'Grouping · 124,500',
              onTap: currencyLocked
                  ? () => _snack(context,
                      'Your ledger already has amounts in ${settings.currency}. '
                      'Ledger doesn\'t convert between currencies, so the '
                      'currency can only change before you add accounts or '
                      'transactions.')
                  : () => pick(
                      'Currency',
                      [for (final c in kCurrencyOptions) '${currencyLabel(c.$1)} · ${c.$2}'],
                      '${currencyLabel(settings.currency)} · ${kCurrencyOptions.firstWhere((c) => c.$1 == settings.currency).$2}',
                      (v) => notifier.update(settings.copyWith(
                          currency: normalizeCurrency(v.split(' · ').first))))),
          _Row('Date format',
              value: formatLedgerDate(DateTime.now(), settings.dateFormat),
              onTap: () => pick('Date format', kDateFormatOptions,
                  settings.dateFormat, (v) => notifier.update(settings.copyWith(dateFormat: v)))),
          _Row('Start of week',
              value: 'Coming soon',
              sub: 'Not applied anywhere yet',
              muted: true,
              onTap: () => comingSoon('Start of week')),
          _Row('Financial month starts',
              value: 'Coming soon',
              sub: 'Not applied anywhere yet',
              muted: true,
              onTap: () => comingSoon('Financial month start')),
          _Row('Appearance',
              value: settings.appearance,
              onTap: () => pick('Appearance', const ['System', 'Light', 'Dark'],
                  settings.appearance, (v) => notifier.update(settings.copyWith(appearance: v)))),
          _Row('Hidden balances',
              value: hidden ? 'On' : 'Off',
              sub: 'Blur amounts until you reveal them',
              onTap: () => ref.read(hiddenBalanceProvider.notifier).toggle()),
        ],
      ),
      (
        'Security',
        [
          _Row('App lock',
              value: lockStatus,
              loading: lockAsync.isLoading,
              onTap: () async {
                await context.push('/app-lock');
                ref.invalidate(appLockStatusProvider);
              }),
          _Row('Lock after',
              value: settings.lockAfter,
              sub: 'Re-lock when backgrounded longer than this',
              onTap: () => pick('Lock after', kLockAfterOptions,
                  settings.lockAfter, (v) => notifier.update(settings.copyWith(lockAfter: v)))),
          _Row('Change passcode', onTap: () async {
            await context.push('/set-passcode');
            ref.invalidate(appLockStatusProvider);
            await ref.read(lockControllerProvider.notifier).refreshLockConfigured();
          }),
        ],
      ),
      (
        'Data',
        [
          _Row('Export data',
              sub: 'Transactions & balances as CSV, via the share sheet',
              asyncTap: () => exportLedgerData(context, ref)),
          _Row('Notifications',
              value: notificationsOn ? 'On' : 'Off',
              sub: 'Card due-date and recurring-review reminders',
              asyncTap: toggleNotifications),
        ],
      ),
      if (kDebugMode)
        (
          'Developer',
          [
            _Row('Edge cases', onTap: () => context.push('/states')),
          ],
        ),
    ];

    final version = info == null ? 'Ledger' : 'Ledger ${info.version} (build ${info.buildNumber})';

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Text('More', style: AppType.screenTitle),
            ),
            const SizedBox(height: 18),
            for (final g in groups) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: _Group(g.$1, g.$2),
              ),
              const SizedBox(height: 16),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: linked
                  ? Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.greenTintBg,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.check_circle_outline,
                              size: 16, color: AppColors.green),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Your ledger is backed up to '
                              '${linkedEmail ?? 'your signed-in account'}. '
                              'Sign in with the same account on any device to restore it.',
                              style: AppType.sans(11.5,
                                  height: 1.5, color: AppColors.greenTintFg),
                            ),
                          ),
                        ],
                      ),
                    )
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => context.push('/account'),
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.amberTintBg,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.info_outline,
                                    size: 16, color: AppColors.amber),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'Your ledger is tied to this device\'s anonymous '
                                    'identity. Losing or resetting the device means '
                                    'losing this data.',
                                    style: AppType.sans(11.5,
                                        height: 1.5, color: AppColors.amberText),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Padding(
                              padding: const EdgeInsets.only(left: 26),
                              child: Text(
                                'Back up your ledger →',
                                style: AppType.sans(11.5,
                                    weight: FontWeight.w600,
                                    color: AppColors.amber),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 2, Insets.xl, 8),
              child: Text(
                linked
                    ? '$version · data synced to your signed-in account.'
                    : '$version · data lives under a private, device-bound identity.',
                textAlign: TextAlign.center,
                style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      content: Text(message, style: AppType.sans(13, color: AppColors.textOnInk)),
      backgroundColor: AppColors.inkCard,
      behavior: SnackBarBehavior.floating,
    ));
}

/// A bottom-sheet single-choice picker that calls [onPick] with the selection.
void _pickSetting(
  BuildContext context, {
  required String title,
  required List<String> options,
  required String current,
  required void Function(String) onPick,
}) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.canvas,
    barrierColor: AppColors.scrim,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Insets.xl, 14, Insets.xl, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(
            child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                    color: AppColors.hairlineStrong, borderRadius: BorderRadius.circular(3))),
          ),
          const SizedBox(height: 16),
          Text(title, style: AppType.sans(16, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          for (final o in options)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                onPick(o);
                Navigator.of(ctx).pop();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(children: [
                  Expanded(child: Text(o, style: AppType.sans(14, weight: FontWeight.w500))),
                  if (o == current) const Icon(Icons.check, size: 18, color: AppColors.green),
                ]),
              ),
            ),
        ]),
      ),
    ),
  );
}

/// One grouped settings card: overline + surface card of rows.
class _Group extends StatelessWidget {
  const _Group(this.title, this.rows);
  final String title;
  final List<_Row> rows;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: Text(title.toUpperCase(), style: AppType.overline),
        ),
        SurfaceCard(
          clip: true,
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                _SettingsRow(rows[i]),
                if (i < rows.length - 1)
                  const Divider(height: 1, thickness: 1, color: AppColors.hairline),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsRow extends StatefulWidget {
  const _SettingsRow(this.row);
  final _Row row;

  @override
  State<_SettingsRow> createState() => _SettingsRowState();
}

class _SettingsRowState extends State<_SettingsRow> {
  bool _busy = false;

  Future<void> _runAsync(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.label,
                  style: AppType.sans(13.5,
                      weight: FontWeight.w500, color: AppColors.textPrimary),
                ),
                if (row.sub.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(row.sub, style: AppType.rowMeta),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (row.loading)
            const ShimmerBox(width: 54, height: 11)
          else if (row.value.isNotEmpty)
            Text(
              row.value,
              style: AppType.sans(12.5,
                  weight: FontWeight.w500, color: AppColors.textTertiary),
            ),
          if (_busy) ...[
            const SizedBox(width: 7),
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.green),
            ),
          ]
          // Chevron only for rows that actually navigate/act.
          else if ((row.onTap ?? row.asyncTap) != null && !row.muted) ...[
            const SizedBox(width: 7),
            const Icon(Icons.chevron_right, size: 15, color: AppColors.textQuaternary),
          ],
        ],
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: row.asyncTap != null ? () => _runAsync(row.asyncTap!) : row.onTap,
      child: row.muted ? Opacity(opacity: .5, child: content) : content,
    );
  }
}
