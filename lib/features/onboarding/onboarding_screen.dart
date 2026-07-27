import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/sample/sample_data.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';

/// Onboarding — add your first account. Gets one real balance into the app in
/// under a minute and sets the expectation that data is manual. Skippable at
/// every step; skipping lands on the (possibly empty) dashboard, not a dead end.
///
/// A bank account requires at least one sub-account; the account total is
/// always derived, never typed. Save persists the account + first sub-account
/// atomically through [AccountWriter].
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  int _selectedType = 0;
  bool _saving = false;
  final _nameController = TextEditingController();
  final _subController = TextEditingController(text: 'Savings');
  final _balanceController = TextEditingController();

  static const _types = [
    (AccountType.bank, 'Bank', 'Savings, FD, salary', AppTone.bank),
    (AccountType.cash, 'Cash', 'Wallet, home cash', AppTone.cash),
    (AccountType.investment, 'Investment', 'Stocks, MF, bonds', AppTone.invest),
    (AccountType.creditCard, 'Credit card', 'Limit and billing cycle', AppTone.cardAlt),
  ];

  @override
  void dispose() {
    _nameController.dispose();
    _subController.dispose();
    _balanceController.dispose();
    super.dispose();
  }

  int get _balanceRupees => int.tryParse(_balanceController.text.trim()) ?? 0;
  bool get _canSave => _nameController.text.trim().isNotEmpty && !_saving;

  Future<void> _save() async {
    final writer = ref.read(accountWriterProvider);
    final type = _types[_selectedType].$1;
    final tone = _types[_selectedType].$4;
    final account = Account(
      id: '',
      name: _nameController.text.trim(),
      type: type,
      colorTone: tone,
      includeInNetWorth: true,
    );

    setState(() => _saving = true);
    try {
      if (writer != null) {
        await writer.createWithFirstSub(
          account: account,
          subName: _subController.text.trim().isEmpty ? 'Main' : _subController.text.trim(),
          openingBalanceMinor: Money.fromMajor(_balanceRupees).minorUnits,
        );
      }
      widget.onDone();
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't save the account — nothing was written.")),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final balanceStr = _balanceRupees > 0
        ? '₹${_balanceRupees.toString()}'
        : '₹0';

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Row(children: [
              Row(children: [
                for (var i = 0; i < 4; i++)
                  Container(
                    margin: const EdgeInsets.only(right: 5),
                    width: 22,
                    height: 3,
                    decoration: BoxDecoration(
                      color: i < 2 ? AppColors.green : AppColors.hairlineStrong,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ]),
              const Spacer(),
              GestureDetector(
                onTap: widget.onDone,
                child: Text('Skip',
                    style: AppType.sans(13, weight: FontWeight.w500, color: AppColors.textSecondary)),
              ),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 34, Insets.xl, 20),
              children: [
                Text('Add your first account',
                    style: AppType.serif(34, color: AppColors.textPrimary, height: 1.15)),
                const SizedBox(height: 10),
                Text(
                  'Ledger keeps balances that you enter and can correct any time — they are not pulled from a bank. Everything syncs securely to your private Ledger cloud account.',
                  style: AppType.sans(13.5, height: 1.6, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 24),
                Text('ACCOUNT TYPE', style: AppType.overline),
                const SizedBox(height: 9),
                GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisSpacing: 9,
                  mainAxisSpacing: 9,
                  childAspectRatio: 2.15,
                  children: [
                    for (final (i, t) in _types.indexed)
                      GestureDetector(
                        onTap: () => setState(() => _selectedType = i),
                        child: Container(
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(Radii.field),
                            border: Border.all(
                              color: _selectedType == i ? AppColors.green : AppColors.hairlineStrong,
                              width: _selectedType == i ? 1.5 : 1,
                            ),
                          ),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(t.$2, style: AppType.sans(13, weight: FontWeight.w600)),
                                const SizedBox(height: 3),
                                Text(t.$3, style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
                              ]),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(Radii.card),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: Column(children: [
                    _fieldRow('Account name', _nameController, 'HDFC Bank', onChanged: (_) => setState(() {})),
                    _fieldRow('First sub-account', _subController, 'Savings'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(children: [
                        SizedBox(
                            width: 120,
                            child: Text('Opening balance',
                                style: AppType.sans(10.5, color: AppColors.textTertiary))),
                        Expanded(
                          child: Row(children: [
                            Text('₹', style: AppType.sans(14, weight: FontWeight.w600)),
                            Expanded(
                              child: TextField(
                                controller: _balanceController,
                                keyboardType: TextInputType.number,
                                onChanged: (_) => setState(() {}),
                                textAlign: TextAlign.right,
                                style: AppType.sans(14, weight: FontWeight.w600, numeric: true),
                                cursorColor: AppColors.green,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  hintText: '0',
                                ),
                              ),
                            ),
                          ]),
                        ),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 10),
                Text(
                  'Total $balanceStr · balances are entered by you. You can correct them any time — corrections are not counted as income.',
                  style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 12),
            child: GestureDetector(
              onTap: _canSave ? _save : null,
              child: Container(
                height: 50,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: _canSave ? AppColors.inkCard : AppColors.fillStrong,
                    borderRadius: BorderRadius.circular(Radii.field)),
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFF2F1EC)))
                    : Text('Save account',
                        style: AppType.sans(14.5,
                            weight: FontWeight.w600,
                            color: _canSave ? AppColors.textOnInk : AppColors.textQuaternary)),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _fieldRow(String label, TextEditingController controller, String hint,
          {ValueChanged<String>? onChanged}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: AppType.sans(10.5, color: AppColors.textTertiary)),
          TextField(
            controller: controller,
            onChanged: onChanged,
            style: AppType.sans(14, weight: FontWeight.w500),
            cursorColor: AppColors.green,
            decoration: InputDecoration(
              isDense: true,
              contentPadding: const EdgeInsets.only(top: 3, bottom: 3),
              border: InputBorder.none,
              hintText: hint,
              hintStyle: AppType.sans(14, weight: FontWeight.w500, color: AppColors.textQuaternary),
            ),
          ),
        ]),
      );
}
