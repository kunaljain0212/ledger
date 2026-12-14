import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../widgets/async.dart';
import '../../widgets/sheets.dart';

/// Edit an account and manage its sub-accounts. All actions persist through
/// [AccountWriter]. The account total is always derived from sub-accounts, so it
/// is never edited here — balances change only via reconcile/transactions.
class EditAccountScreen extends ConsumerStatefulWidget {
  const EditAccountScreen({super.key, required this.accountId});
  final String accountId;

  @override
  ConsumerState<EditAccountScreen> createState() => _EditAccountScreenState();
}

class _EditAccountScreenState extends ConsumerState<EditAccountScreen> {
  final _name = TextEditingController();
  final _institution = TextEditingController();
  final _limit = TextEditingController();
  final _stmtDay = TextEditingController();
  final _dueDay = TextEditingController();
  AccountType _type = AccountType.bank;
  bool _includeInNetWorth = true;
  bool _loaded = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _institution.dispose();
    _limit.dispose();
    _stmtDay.dispose();
    _dueDay.dispose();
    super.dispose();
  }

  void _hydrate(Account a) {
    if (_loaded) return;
    _loaded = true;
    _name.text = a.name;
    _institution.text = a.institution ?? '';
    _type = a.type;
    _includeInNetWorth = a.includeInNetWorth;
    final card = a.card;
    if (card != null) {
      if (card.limitMinor > 0) _limit.text = (card.limitMinor ~/ 100).toString();
      if (card.statementDay != null) _stmtDay.text = card.statementDay.toString();
      if (card.dueDay != null) _dueDay.text = card.dueDay.toString();
    }
  }

  /// 1–31 or null; out-of-range entries are treated as unset.
  static int? _day(TextEditingController c) {
    final v = int.tryParse(c.text.trim());
    return (v != null && v >= 1 && v <= 31) ? v : null;
  }

  /// The card details as stored fields, or null when not a credit card.
  Map<String, dynamic>? _cardMap(Account a) {
    if (_type != AccountType.creditCard) return a.card?.toMap();
    final limit = int.tryParse(_limit.text.trim());
    if (limit == null && _day(_stmtDay) == null && _day(_dueDay) == null) {
      return a.card?.toMap();
    }
    return CreditCardInfo(
      limitMinor: limit != null
          ? Money.fromMajor(limit).minorUnits
          : (a.card?.limitMinor ?? 0),
      statementDay: _day(_stmtDay) ?? a.card?.statementDay,
      dueDay: _day(_dueDay) ?? a.card?.dueDay,
      last4: a.card?.last4,
      nickname: a.card?.nickname,
    ).toMap();
  }

  Future<void> _save() async {
    final writer = ref.read(accountWriterProvider);
    final account = ref.read(ledgerRepositoryProvider).accountById(widget.accountId);
    if (writer == null || account == null || _name.text.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      await writer.update(widget.accountId, {
        'name': _name.text.trim(),
        'institution': _institution.text.trim().isEmpty ? null : _institution.text.trim(),
        'type': _type.name,
        'includeInNetWorth': _includeInNetWorth,
        'card': _cardMap(account),
      });
      if (mounted) {
        _snack('Account updated');
        _close();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        _snack("Couldn't save — nothing changed.");
      }
    }
  }

  Future<void> _pickType() async {
    final picked = await showPickerSheet(context,
        title: 'Account type',
        searchHint: 'Type',
        items: [for (final t in AccountType.values) PickerItem(id: t.name, label: t.label)],
        selectedId: _type.name);
    if (picked != null) setState(() => _type = AccountType.values.byName(picked));
  }

  Future<void> _addSub() async {
    final result = await _subDialog(title: 'Add sub-account');
    if (result == null) return;
    final writer = ref.read(accountWriterProvider);
    try {
      await writer?.addSubAccount(widget.accountId,
          name: result.$1, openingBalanceMinor: Money.fromMajor(result.$2).minorUnits);
    } catch (_) {
      if (mounted) _snack("Couldn't add the sub-account — nothing changed.");
    }
  }

  Future<void> _renameSub(SubAccount sub) async {
    final name = await _textDialog(title: 'Rename sub-account', initial: sub.name, hint: 'Name');
    if (name == null || name.trim().isEmpty) return;
    try {
      await ref
          .read(accountWriterProvider)
          ?.updateSubAccount(widget.accountId, sub.id, {'name': name.trim()});
    } catch (_) {
      if (mounted) _snack("Couldn't rename — nothing changed.");
    }
  }

  Future<void> _archiveSub(SubAccount sub) async {
    final ok = await showLedgerConfirm(context,
        title: 'Archive ${sub.name}?',
        body: 'It will be hidden from active lists. History is kept.',
        confirmLabel: 'Archive',
        destructive: false);
    if (!ok) return;
    try {
      await ref.read(accountWriterProvider)?.archiveSubAccount(widget.accountId, sub.id);
    } catch (_) {
      if (mounted) _snack("Couldn't archive — nothing changed.");
    }
  }

  Future<void> _archiveAccount(Account a) async {
    final ok = await showLedgerConfirm(context,
        title: 'Archive ${a.name}?',
        body: 'The account is hidden from active lists but its history and '
            'balances are preserved. You can restore it later.',
        confirmLabel: 'Archive',
        destructive: false);
    if (!ok || !mounted) return;
    try {
      await ref.read(accountWriterProvider)?.archive(widget.accountId);
      if (mounted) _close();
    } catch (_) {
      if (mounted) _snack("Couldn't archive — nothing changed.");
    }
  }

  Future<void> _deleteAccount(Account a) async {
    final ok = await showLedgerConfirm(context,
        title: 'Delete ${a.name}?',
        body: 'This permanently removes the account and all its sub-accounts. '
            'Existing transactions keep their labels. This cannot be undone.',
        confirmLabel: 'Delete');
    if (!ok || !mounted) return;
    try {
      await ref.read(accountWriterProvider)?.delete(widget.accountId);
      if (mounted) _close();
    } catch (_) {
      if (mounted) _snack("Couldn't delete — nothing changed.");
    }
  }

  void _close() {
    if (GoRouter.of(context).canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg, style: AppType.sans(13, color: AppColors.textOnInk)),
        backgroundColor: AppColors.inkCard,
        behavior: SnackBarBehavior.floating,
      ));

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final account = repo.accountById(widget.accountId);
    if (account == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        // The account may just not have loaded yet — shimmer the form rows
        // instead of showing an empty screen.
        body: SafeArea(
          child: Column(children: [
            const BackHeader(label: 'Accounts'),
            const SizedBox(height: 12),
            if (!repo.loaded)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: _card(const [ShimmerRows(rows: 4)]),
              ),
          ]),
        ),
      );
    }
    _hydrate(account);
    final subs = repo.subsOf(account.id);
    final canSave = _name.text.trim().isNotEmpty && !_saving;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 6, Insets.xl, 12),
            child: Row(children: [
              GestureDetector(
                onTap: _close,
                child: Text('Cancel',
                    style: AppType.sans(14, weight: FontWeight.w500, color: AppColors.textSecondary)),
              ),
              Expanded(
                  child: Text('Edit account',
                      textAlign: TextAlign.center, style: AppType.sans(15, weight: FontWeight.w600))),
              GestureDetector(
                onTap: canSave ? _save : null,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: canSave ? AppColors.green : AppColors.fillStrong,
                      borderRadius: BorderRadius.circular(10)),
                  child: _saving
                      ? const SizedBox(
                          width: 15, height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFEAF3EC)))
                      : Text('Save',
                          style: AppType.sans(13,
                              weight: FontWeight.w600,
                              color: canSave ? AppColors.textOnInk : AppColors.textQuaternary)),
                ),
              ),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 6, Insets.xl, 40),
              children: [
                _card([
                  _fieldRow('Name', child: TextField(
                    controller: _name,
                    onChanged: (_) => setState(() {}),
                    style: AppType.sans(13.5, weight: FontWeight.w500),
                    cursorColor: AppColors.green,
                    decoration: _dec('Account name'),
                  )),
                  _divider(),
                  _fieldRow('Institution', child: TextField(
                    controller: _institution,
                    style: AppType.sans(13.5, weight: FontWeight.w500),
                    cursorColor: AppColors.green,
                    decoration: _dec('Optional'),
                  )),
                  _divider(),
                  _navRow('Type', _type.label, _pickType),
                  _divider(),
                  _switchRow('Include in net worth', _includeInNetWorth,
                      (v) => setState(() => _includeInNetWorth = v)),
                ]),
                if (_type == AccountType.creditCard) ...[
                  const SizedBox(height: 20),
                  Text('CARD DETAILS', style: AppType.overline),
                  const SizedBox(height: 9),
                  _card([
                    _fieldRow('Credit limit (${MoneyFormatter.ledgerSymbol})', child: TextField(
                      controller: _limit,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: AppType.sans(13.5, weight: FontWeight.w500),
                      cursorColor: AppColors.green,
                      decoration: _dec('e.g. 200000'),
                    )),
                    _divider(),
                    _fieldRow('Statement day (1–31)', child: TextField(
                      controller: _stmtDay,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(2),
                      ],
                      style: AppType.sans(13.5, weight: FontWeight.w500),
                      cursorColor: AppColors.green,
                      decoration: _dec('e.g. 18'),
                    )),
                    _divider(),
                    _fieldRow('Payment due day (1–31)', child: TextField(
                      controller: _dueDay,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(2),
                      ],
                      style: AppType.sans(13.5, weight: FontWeight.w500),
                      cursorColor: AppColors.green,
                      decoration: _dec('e.g. 5'),
                    )),
                  ]),
                  const SizedBox(height: 6),
                  Text(
                    'These power statements, due-date reminders and utilisation.',
                    style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
                  ),
                ],
                const SizedBox(height: 20),
                Row(children: [
                  Text('SUB-ACCOUNTS', style: AppType.overline),
                  const Spacer(),
                  GestureDetector(
                    onTap: _addSub,
                    child: Text('+ Add', style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.green)),
                  ),
                ]),
                const SizedBox(height: 9),
                _card([
                  for (final (i, s) in subs.indexed) ...[
                    if (i > 0) _divider(),
                    _subRow(s),
                  ],
                  if (subs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text('No sub-accounts yet.',
                          style: AppType.sans(12.5, color: AppColors.textTertiary)),
                    ),
                ]),
                const SizedBox(height: 26),
                _dangerButton('Archive account', AppColors.amberText, () => _archiveAccount(account)),
                const SizedBox(height: 9),
                _dangerButton('Delete account', AppColors.terracotta, () => _deleteAccount(account)),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _subRow(SubAccount s) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name, style: AppType.rowTitle),
              const SizedBox(height: 2),
              Text(MoneyFormatter.magnitude(s.balance),
                  style: AppType.sans(11.5, color: AppColors.textTertiary, numeric: true)),
            ]),
          ),
          GestureDetector(
            onTap: () => _renameSub(s),
            child: Icon(Icons.edit_outlined, size: 18, color: AppColors.neutralFg),
          ),
          const SizedBox(width: 16),
          GestureDetector(
            onTap: () => _archiveSub(s),
            child: const Icon(Icons.archive_outlined, size: 18, color: AppColors.textTertiary),
          ),
        ]),
      );

  Widget _card(List<Widget> children) => Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.card),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Column(children: children),
      );

  Widget _divider() => const Divider(height: 1, thickness: 1, color: AppColors.hairline);

  InputDecoration _dec(String hint) => InputDecoration(
        isDense: true,
        border: InputBorder.none,
        hintText: hint,
        hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary),
      );

  Widget _fieldRow(String label, {required Widget child}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(children: [
          SizedBox(width: 92, child: Text(label, style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
          Expanded(child: child),
        ]),
      );

  Widget _navRow(String label, String value, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(children: [
            SizedBox(width: 92, child: Text(label, style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
            Expanded(child: Text(value, style: AppType.sans(13.5, weight: FontWeight.w500))),
            const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
          ]),
        ),
      );

  Widget _switchRow(String label, bool value, ValueChanged<bool> onChanged) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Row(children: [
          Expanded(child: Text(label, style: AppType.sans(13.5, weight: FontWeight.w500))),
          Switch.adaptive(value: value, activeTrackColor: AppColors.green, onChanged: onChanged),
        ]),
      );

  /// Label of the destructive action currently running, so the tapped button
  /// shows a spinner and neither of them can be fired twice.
  String? _dangerBusy;

  Widget _dangerButton(String label, Color fg, Future<void> Function() onTap) => GestureDetector(
        onTap: _dangerBusy != null
            ? null
            : () async {
                setState(() => _dangerBusy = label);
                try {
                  await onTap();
                } finally {
                  if (mounted) setState(() => _dangerBusy = null);
                }
              },
        child: Container(
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(Radii.button),
            border: Border.all(color: AppColors.hairlineStrong),
          ),
          child: _dangerBusy == label
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: fg))
              : Text(label, style: AppType.sans(13.5, weight: FontWeight.w600, color: fg)),
        ),
      );

  Future<String?> _textDialog({required String title, String initial = '', required String hint}) {
    final ctrl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.canvas,
        title: Text(title, style: AppType.sans(16, weight: FontWeight.w600)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          cursorColor: AppColors.green,
          decoration: _dec(hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<(String, int)?> _subDialog({required String title}) {
    final nameCtrl = TextEditingController();
    final balCtrl = TextEditingController();
    return showDialog<(String, int)>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.canvas,
        title: Text(title, style: AppType.sans(16, weight: FontWeight.w600)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameCtrl, autofocus: true, cursorColor: AppColors.green, decoration: _dec('Name')),
          const SizedBox(height: 8),
          TextField(
            controller: balCtrl,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            cursorColor: AppColors.green,
            decoration: _dec('Opening balance (${MoneyFormatter.ledgerSymbol})'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
            onPressed: () {
              if (nameCtrl.text.trim().isEmpty) return;
              Navigator.pop(ctx, (nameCtrl.text.trim(), int.tryParse(balCtrl.text.trim()) ?? 0));
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }
}
