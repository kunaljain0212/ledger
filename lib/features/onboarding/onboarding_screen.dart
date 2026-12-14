import '../../core/money/money_formatter.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/sample/sample_data.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../widgets/async.dart';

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
  final _limitController = TextEditingController();
  final _stmtDayController = TextEditingController();
  final _dueDayController = TextEditingController();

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
    _limitController.dispose();
    _stmtDayController.dispose();
    _dueDayController.dispose();
    super.dispose();
  }

  bool _linkingGoogle = false;

  /// Flipped on the first Save press with an empty name, so the form stays
  /// quiet until the user has actually asked to save.
  bool _showErrors = false;

  int get _balanceRupees => int.tryParse(_balanceController.text.trim()) ?? 0;
  String? get _nameError =>
      _nameController.text.trim().isEmpty ? 'Give this account a name.' : null;
  bool get _isCard => _types[_selectedType].$1 == AccountType.creditCard;

  /// One-tap Google backup from onboarding. Links the current anonymous
  /// identity so the ledger survives reinstall. If that Google account already
  /// owns a ledger, we send the user to the full Account screen where the
  /// sign-in-and-switch flow (with its explicit warning) lives.
  Future<void> _backupWithGoogle() async {
    if (_linkingGoogle) return;
    setState(() => _linkingGoogle = true);
    try {
      final cred = await ref.read(authServiceProvider).linkWithGoogle();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Backed up as ${cred.user?.email ?? 'your Google account'}.'),
        ));
      }
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      const inUse = {
        'credential-already-in-use',
        'email-already-in-use',
        'account-exists-with-different-credential',
      };
      if (inUse.contains(e.code)) {
        context.push('/account');
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't back up: ${e.message ?? e.code}")),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Something went wrong: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _linkingGoogle = false);
    }
  }

  /// Parses a day-of-month field; only 1–31 is accepted.
  int? _day(TextEditingController c) {
    final v = int.tryParse(c.text.trim());
    return (v != null && v >= 1 && v <= 31) ? v : null;
  }

  Future<void> _save() async {
    final writer = ref.read(accountWriterProvider);
    if (writer == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Not signed in — the account was not saved.')),
      );
      return;
    }
    final type = _types[_selectedType].$1;
    final tone = _types[_selectedType].$4;

    // Credit-card details are optional, but when given they power statements,
    // due-date reminders and utilisation.
    CreditCardInfo? cardInfo;
    if (_isCard) {
      final limit = int.tryParse(_limitController.text.trim());
      final stmtDay = _day(_stmtDayController);
      final dueDay = _day(_dueDayController);
      if (limit != null || stmtDay != null || dueDay != null) {
        cardInfo = CreditCardInfo(
          limitMinor: Money.fromMajor(limit ?? 0).minorUnits,
          statementDay: stmtDay,
          dueDay: dueDay,
        );
      }
    }

    final account = Account(
      id: '',
      name: _nameController.text.trim(),
      type: type,
      colorTone: tone,
      includeInNetWorth: true,
      card: cardInfo,
    );

    setState(() => _saving = true);
    try {
      // A card's outstanding is carried as a negative balance (liability);
      // asset accounts store what you have as a positive balance.
      final signedOpening =
          (_isCard ? -1 : 1) * Money.fromMajor(_balanceRupees).minorUnits;
      await writer.createWithFirstSub(
        account: account,
        subName: _subController.text.trim().isEmpty ? 'Main' : _subController.text.trim(),
        openingBalanceMinor: signedOpening,
      );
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

  /// Optional backup prompt. When already linked, shows a confirmation row;
  /// when anonymous, offers one-tap Google and a route to the email option.
  Widget _buildBackupCard() {
    final userAsync = ref.watch(currentUserProvider);
    // Don't offer "Continue with Google" before we know whether this identity
    // is already linked — shimmer the card instead.
    if (userAsync.isLoading) {
      return const ShimmerBox(width: double.infinity, height: 48, radius: Radii.button);
    }
    final user = userAsync.valueOrNull;
    final linked = user != null && !user.isAnonymous;
    if (linked) {
      return Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: AppColors.greenTintBg,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: Row(children: [
          const Icon(Icons.cloud_done_outlined, size: 18, color: AppColors.green),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Backed up as ${user.email ?? 'your account'}.',
                style: AppType.sans(12.5, weight: FontWeight.w500)),
          ),
        ]),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      GestureDetector(
        onTap: _linkingGoogle ? null : _backupWithGoogle,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.inkCard,
            borderRadius: BorderRadius.circular(Radii.button),
          ),
          child: _linkingGoogle
              ? const SizedBox(
                  width: 18, height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : Text('Continue with Google',
                  style: AppType.sans(14, weight: FontWeight.w600, color: AppColors.textOnInk)),
        ),
      ),
      const SizedBox(height: 8),
      Center(
        child: GestureDetector(
          onTap: () => context.push('/account'),
          child: Text('Back up with email instead',
              style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.green)),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final balanceStr = _balanceRupees > 0
        ? '${MoneyFormatter.ledgerSymbol}$_balanceRupees'
        : '${MoneyFormatter.ledgerSymbol}0';

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Row(children: [
              // Single-step flow — no multi-step progress indicator.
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
                  'Ledger keeps balances that you enter and can correct any time — they are not pulled from a bank.',
                  style: AppType.sans(13.5, height: 1.6, color: AppColors.textSecondary),
                ),
                // Only installs still on an anonymous identity need the backup
                // prompt; signed-in users already have an account.
                if (ref.watch(currentUserProvider).valueOrNull?.isAnonymous ?? false) ...[
                  const SizedBox(height: 20),
                  _buildBackupCard(),
                ],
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
                    _fieldRow('Account name', _nameController, 'HDFC Bank',
                        onChanged: (_) => setState(() {}),
                        error: _showErrors ? _nameError : null),
                    _fieldRow('First sub-account', _subController, 'Savings'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(children: [
                        SizedBox(
                            width: 120,
                            child: Text(_isCard ? 'Current outstanding' : 'Opening balance',
                                style: AppType.sans(10.5, color: AppColors.textTertiary))),
                        Expanded(
                          child: Row(children: [
                            Text(MoneyFormatter.ledgerSymbol, style: AppType.sans(14, weight: FontWeight.w600)),
                            Expanded(
                              child: TextField(
                                controller: _balanceController,
                                keyboardType: TextInputType.number,
                                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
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
                if (_isCard) ...[
                  const SizedBox(height: 12),
                  Text('CARD DETAILS · OPTIONAL', style: AppType.overline),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(Radii.card),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Column(children: [
                      _fieldRow('Credit limit (${MoneyFormatter.ledgerSymbol})', _limitController, 'e.g. 200000',
                          digits: true),
                      _fieldRow('Statement day (1–31)', _stmtDayController, 'e.g. 18',
                          digits: true, maxLength: 2),
                      _fieldRow('Payment due day (1–31)', _dueDayController, 'e.g. 5',
                          digits: true, maxLength: 2),
                    ]),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'These power statements, due-date reminders and utilisation. You can add or change them later from Edit card.',
                    style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  _isCard
                      ? 'Outstanding $balanceStr · counted as card debt, never as income. You can correct it any time.'
                      : 'Total $balanceStr · balances are entered by you. You can correct them any time — corrections are not counted as income.',
                  style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 12),
            // Stays tappable with an empty name — pressing it points at the
            // field instead of doing nothing.
            child: GestureDetector(
              onTap: _saving
                  ? null
                  : () => _nameError == null
                      ? _save()
                      : setState(() => _showErrors = true),
              child: Container(
                height: 50,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: AppColors.inkCard,
                    borderRadius: BorderRadius.circular(Radii.field)),
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFF2F1EC)))
                    : Text('Save account',
                        style: AppType.sans(14.5,
                            weight: FontWeight.w600, color: AppColors.textOnInk)),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _fieldRow(String label, TextEditingController controller, String hint,
          {ValueChanged<String>? onChanged,
          bool digits = false,
          int? maxLength,
          String? error}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.hairline))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: AppType.sans(10.5,
                  color: error == null ? AppColors.textTertiary : AppColors.terracottaText)),
          TextField(
            controller: controller,
            onChanged: onChanged,
            keyboardType: digits ? TextInputType.number : TextInputType.text,
            inputFormatters: [
              if (digits) FilteringTextInputFormatter.digitsOnly,
              if (maxLength != null) LengthLimitingTextInputFormatter(maxLength),
            ],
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
          if (error != null)
            Text(error,
                style: AppType.sans(11, height: 1.3, color: AppColors.terracottaText)),
        ]),
      );
}
