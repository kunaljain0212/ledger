import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/app_settings.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../widgets/common.dart';

/// A single settings row description.
class _Row {
  const _Row(this.label, {this.value = '', this.sub = '', this.onTap});
  final String label;
  final String value;
  final String sub;
  final VoidCallback? onTap;
}

/// The "More" tab: grouped app settings. Every row is live — navigation,
/// a toggle, or a picker that persists to the user's settings doc. Destructive
/// and unused rows (delete-all, export/import, cloud backup) are intentionally
/// absent: this is a personal single-user app.
class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final settings = ref.watch(appSettingsProvider);
    final hidden = ref.watch(hiddenBalanceProvider);

    final activeRecurring =
        repo.recurringRules.where((r) => r.state == RecurringState.enabled).length;

    void pick(String title, List<String> options, String current, void Function(String) apply) {
      _pickSetting(context, title: title, options: options, current: current, onPick: apply);
    }

    final notifier = ref.read(appSettingsProvider.notifier);

    final groups = <(String, List<_Row>)>[
      (
        'Ledger',
        [
          _Row('Recurring transactions',
              value: '$activeRecurring active', onTap: () => context.push('/recurring')),
          _Row('Tags', value: '${repo.tags.length}', onTap: () => context.push('/tags')),
        ],
      ),
      (
        'Preferences',
        [
          _Row('Currency',
              value: settings.currency,
              sub: 'Indian grouping · 1,24,500',
              onTap: () => pick('Currency', const ['₹ INR', '\$ USD', '€ EUR', '£ GBP'],
                  settings.currency, (v) => notifier.update(settings.copyWith(currency: v)))),
          _Row('Date format',
              value: settings.dateFormat,
              onTap: () => pick('Date format', const ['26 Jul 2026', 'Jul 26, 2026', '2026-07-26', '26/07/2026'],
                  settings.dateFormat, (v) => notifier.update(settings.copyWith(dateFormat: v)))),
          _Row('Start of week',
              value: settings.startOfWeek,
              onTap: () => pick('Start of week', const ['Monday', 'Sunday'],
                  settings.startOfWeek, (v) => notifier.update(settings.copyWith(startOfWeek: v)))),
          _Row('Financial month starts',
              value: settings.financialMonthStart,
              onTap: () => pick('Financial month starts', const ['1st', '5th', '15th', '25th', 'Last day'],
                  settings.financialMonthStart, (v) => notifier.update(settings.copyWith(financialMonthStart: v)))),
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
          _Row('App lock', value: 'Face ID', onTap: () => context.push('/lock')),
          _Row('Lock after',
              value: settings.lockAfter,
              onTap: () => pick('Lock after', const ['Immediately', 'After 1 minute', 'After 5 minutes', 'After 15 minutes'],
                  settings.lockAfter, (v) => notifier.update(settings.copyWith(lockAfter: v)))),
          _Row('Change passcode', onTap: () => context.push('/set-passcode')),
        ],
      ),
      (
        'Developer',
        [
          _Row('Edge cases', onTap: () => context.push('/states')),
        ],
      ),
    ];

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
              padding: const EdgeInsets.fromLTRB(Insets.xl, 2, Insets.xl, 8),
              child: Text(
                'Ledger 1.0 (build 118) · your data syncs securely to your Ledger cloud account.',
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
                  const Divider(height: 1, thickness: 1, color: Color(0x12171814)),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow(this.row);
  final _Row row;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: row.onTap,
      child: Padding(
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
            if (row.value.isNotEmpty)
              Text(
                row.value,
                style: AppType.sans(12.5,
                    weight: FontWeight.w500, color: AppColors.textTertiary),
              ),
            const SizedBox(width: 7),
            const Icon(Icons.chevron_right, size: 15, color: Color(0xFFC6C9BE)),
          ],
        ),
      ),
    );
  }
}
