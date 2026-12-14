import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/analytics.dart';
import '../../data/app_settings.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../widgets/async.dart';
import 'onboarding_gate.dart';

/// The one setup step: the ledger currency. Preselected from the device region
/// (INR for the launch market), so it is a single tap. A starting balance is
/// offered but optional — "Continue" goes straight to the dashboard.
class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key});

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  late String _currency = _initialCurrency();

  /// A currency already saved on the profile (e.g. setup interrupted after
  /// it was written) wins over the region guess.
  String _initialCurrency() {
    final saved = ref.read(userDocProvider).valueOrNull?.data()?['settings']
        as Map<String, dynamic>?;
    if (saved?['currency'] != null) return normalizeCurrency(saved!['currency'] as String);
    return currencyForRegion(
        WidgetsBinding.instance.platformDispatcher.locale.countryCode);
  }

  /// Saves the currency and marks onboarding done. Firestore applies both
  /// locally first, so the gate lets the user in at once (even offline) and
  /// the server catches up.
  void _finish({required bool addAccount}) {
    final refs = ref.read(firestoreRefsProvider);
    if (refs == null) return; // signed out meanwhile; the gate handles it
    final settings = ref.read(appSettingsProvider.notifier);
    settings.update(ref.read(appSettingsProvider).copyWith(currency: _currency));
    markOnboardingComplete(refs.userDoc).catchError((Object _) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("Couldn't save your setup — check your connection.")));
    });
    ref.read(analyticsProvider).log('onboarding_completed', {
      'variant': kOnboardingVariant,
      'currency': _currency,
      'added_account': addAccount ? 1 : 0,
    });
    if (addAccount) context.go('/onboarding');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 28, Insets.xl, 16),
              children: [
                Semantics(
                  header: true,
                  child: Text('Which currency do you use?',
                      style: AppType.serif(32, height: 1.15)),
                ),
                const SizedBox(height: 10),
                Text(
                  'Ledger records every amount in this currency. You can '
                  'change it in Settings until you add your first account or '
                  'transaction.',
                  style: AppType.sans(14, height: 1.5, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 20),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(Radii.card),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: RadioGroup<String>(
                    groupValue: _currency,
                    onChanged: (v) => setState(() => _currency = v ?? _currency),
                    child: Column(children: [
                      for (final (i, c) in kCurrencyOptions.indexed) ...[
                        RadioListTile<String>(
                          value: c.$1,
                          activeColor: AppColors.green,
                          title: Text(c.$2,
                              style: AppType.sans(14.5, weight: FontWeight.w500)),
                          secondary: Text(currencyLabel(c.$1),
                              style: AppType.sans(13.5,
                                  weight: FontWeight.w600,
                                  color: AppColors.textSecondary)),
                        ),
                        if (i < kCurrencyOptions.length - 1)
                          const Divider(height: 1, color: AppColors.hairline),
                      ],
                    ]),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Amounts will look like ${MoneyFormatter.magnitude(Money(12450000, currency: _currency))}.',
                  style: AppType.sans(12.5, color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 12),
            child: Column(children: [
              BusyButton(
                label: 'Continue',
                height: 52,
                fontSize: 15,
                onTap: () async => _finish(addAccount: false),
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => _finish(addAccount: true),
                style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                child: Text('Add a starting balance first',
                    style: AppType.sans(14,
                        weight: FontWeight.w600, color: AppColors.green)),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
