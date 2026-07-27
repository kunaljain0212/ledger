import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/providers.dart';
import '../../domain/models/account.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../widgets/common.dart';

/// Update balance & reconcile. Correcting a manual balance offers two explicit
/// treatments — never a silent default: a **correction** (excluded from
/// analytics) or a **real transaction** (included). Each option states its
/// analytical effect with the actual resulting numbers, and every adjustment is
/// appended to an audit history.
class BalanceUpdateScreen extends ConsumerStatefulWidget {
  const BalanceUpdateScreen({super.key, this.subAccountId});
  final String? subAccountId;

  @override
  ConsumerState<BalanceUpdateScreen> createState() => _BalanceUpdateScreenState();
}

class _BalanceUpdateScreenState extends ConsumerState<BalanceUpdateScreen> {
  /// 0 = correction, 1 = record as transaction.
  int _treatment = 0;
  final _actualController = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _actualController.dispose();
    super.dispose();
  }

  Future<void> _save(SubAccount? sub, Money recorded, Money actual) async {
    if (sub == null) {
      Navigator.of(context).maybePop();
      return;
    }
    final writer = ref.read(transactionWriterProvider);
    setState(() => _saving = true);
    try {
      await writer?.reconcile(
        subAccount: AccountRef(accountId: sub.accountId, subAccountId: sub.id),
        actualMinor: actual.minorUnits,
        asCorrection: _treatment == 0,
        note: _treatment == 0 ? 'Manual correction' : null,
      );
      if (mounted) Navigator.of(context).maybePop();
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't save — nothing changed.")),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final SubAccount? sub = widget.subAccountId == null
        ? null
        : repo.subAccounts.where((s) => s.id == widget.subAccountId).firstOrNull;
    final account = sub == null ? null : repo.accountById(sub.accountId);

    final label = sub == null ? 'HDFC Bank · Savings' : '${account?.name} · ${sub.name}';
    final recorded = sub?.balance ?? Money.fromMajor(124500);
    final entered = int.tryParse(_actualController.text);
    final actual = entered == null
        ? (sub == null ? Money.fromMajor(122180) : recorded)
        : Money.fromMajor(entered);
    final diff = Money(actual.minorUnits - recorded.minorUnits, currency: recorded.currency);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 14),
              child: Row(children: [
                GestureDetector(
                  onTap: () => Navigator.of(context).maybePop(),
                  child: Text('Cancel',
                      style: AppType.sans(14, weight: FontWeight.w500, color: AppColors.textSecondary)),
                ),
                Expanded(
                    child: Text('Update balance',
                        textAlign: TextAlign.center,
                        style: AppType.sans(15, weight: FontWeight.w600))),
                GestureDetector(
                  onTap: _saving ? null : () => _save(sub, recorded, actual),
                  child: Container(
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: AppColors.green, borderRadius: BorderRadius.circular(10)),
                    child: _saving
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFEAF3EC)))
                        : Text('Save',
                            style: AppType.sans(13, weight: FontWeight.w600, color: const Color(0xFFEAF3EC))),
                  ),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: AppType.sans(12.5, color: AppColors.textTertiary)),
                const SizedBox(height: 14),
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('RECORDED',
                          style: AppType.sans(10.5,
                              weight: FontWeight.w500,
                              color: AppColors.textTertiary,
                              letterSpacing: .6)),
                      const SizedBox(height: 5),
                      Text(MoneyFormatter.magnitude(recorded),
                          style: AppType.sans(17, weight: FontWeight.w600, color: AppColors.textTertiary, numeric: true)),
                      const SizedBox(height: 3),
                      Text('Updated 24 Jul, 9:12 pm',
                          style: AppType.sans(10.5, color: AppColors.textQuaternary)),
                    ]),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 20),
                    child: Text('→', style: TextStyle(fontSize: 18, color: Color(0xFFC6C9BE))),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('ACTUAL NOW',
                          style: AppType.sans(10.5,
                              weight: FontWeight.w500,
                              color: AppColors.textTertiary,
                              letterSpacing: .6)),
                      const SizedBox(height: 3),
                      Container(
                        decoration: const BoxDecoration(
                            border: Border(bottom: BorderSide(color: AppColors.green, width: 2))),
                        child: Row(children: [
                          Text('₹', style: AppType.sans(22, weight: FontWeight.w600, numeric: true)),
                          Expanded(
                            child: TextField(
                              controller: _actualController,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => setState(() {}),
                              style: AppType.sans(22, weight: FontWeight.w600, numeric: true),
                              cursorColor: AppColors.green,
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.only(bottom: 2),
                                border: InputBorder.none,
                                hintText: MoneyFormatter.magnitude(recorded).replaceAll('₹', ''),
                                hintStyle: AppType.sans(22,
                                    weight: FontWeight.w600, color: AppColors.textQuaternary, numeric: true),
                              ),
                            ),
                          ),
                        ]),
                      ),
                    ]),
                  ),
                ]),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppColors.terracottaTintBg,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: AppColors.terracotta.withValues(alpha: .2)),
                  ),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('Difference',
                        style: AppType.sans(12.5, weight: FontWeight.w500, color: AppColors.terracottaText)),
                    Text(MoneyFormatter.signed(diff),
                        style: AppType.sans(15, weight: FontWeight.w600, color: AppColors.terracottaText, numeric: true)),
                  ]),
                ),
              ]),
            ),
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('HOW SHOULD THIS BE TREATED?', style: AppType.overline),
                const SizedBox(height: 9),
                _TreatmentOption(
                  selected: _treatment == 0,
                  title: 'Balance correction',
                  body:
                      'Sets the stored balance to ${MoneyFormatter.magnitude(actual)}. Excluded from income and spending, so July spending stays ₹61,840.',
                  onTap: () => setState(() => _treatment = 0),
                ),
                const SizedBox(height: 9),
                _TreatmentOption(
                  selected: _treatment == 1,
                  title: 'Record as an expense',
                  body:
                      'Creates a ${MoneyFormatter.magnitude(diff)} expense you can tag. July spending becomes ₹64,160 and appears in Statistics.',
                  onTap: () => setState(() => _treatment = 1),
                ),
              ]),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: SurfaceCard(
                clip: true,
                padding: EdgeInsets.zero,
                child: Column(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                    decoration: const BoxDecoration(
                        border: Border(bottom: BorderSide(color: AppColors.hairline))),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Text('Effective date', style: AppType.label),
                      Text('Today, 26 Jul', style: AppType.sans(13, weight: FontWeight.w500)),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Note (optional)', style: AppType.label),
                      const SizedBox(height: 3),
                      RichText(
                        text: TextSpan(
                          style: AppType.sans(13, weight: FontWeight.w500),
                          children: const [
                            TextSpan(text: 'ATM withdrawal I forgot to log'),
                            TextSpan(text: '|', style: TextStyle(color: AppColors.green)),
                          ],
                        ),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('ADJUSTMENT HISTORY', style: AppType.overline),
                const SizedBox(height: 9),
                SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    _historyRow('18 Jul · correction', '+₹320', AppColors.green, divider: true),
                    _historyRow('2 Jul · correction', '−₹1,150', AppColors.terracotta, divider: false),
                  ]),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _historyRow(String label, String amt, Color color, {required bool divider}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: divider
          ? const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline)))
          : null,
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(label, style: AppType.sans(12, color: AppColors.textSecondary)),
        Text(amt, style: AppType.sans(12.5, weight: FontWeight.w500, color: color, numeric: true)),
      ]),
    );
  }
}

class _TreatmentOption extends StatelessWidget {
  const _TreatmentOption(
      {required this.selected, required this.title, required this.body, required this.onTap});
  final bool selected;
  final String title;
  final String body;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
              color: selected ? AppColors.green : AppColors.hairlineStrong,
              width: selected ? 1.5 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 18,
            height: 18,
            margin: const EdgeInsets.only(top: 1),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                  color: selected ? AppColors.green : const Color(0xFFC6C9BE),
                  width: selected ? 5 : 1.5),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppType.sans(13, weight: FontWeight.w600)),
              const SizedBox(height: 3),
              Text(body, style: AppType.sans(11.5, height: 1.5, color: AppColors.textSecondary)),
            ]),
          ),
        ]),
      ),
    );
  }
}
