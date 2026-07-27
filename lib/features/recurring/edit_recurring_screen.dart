import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../../domain/models/tag.dart';
import '../../domain/recurrence.dart';
import '../../widgets/sheets.dart';

/// Create or edit a recurring rule. Persists through [RecurringWriter]
/// (create/update). A new rule's first occurrence is set strictly in the future
/// so saving never retroactively generates a past entry; the client-side
/// catch-up then materialises occurrences as they come due.
class EditRecurringScreen extends ConsumerStatefulWidget {
  const EditRecurringScreen({super.key, this.existing});
  final RecurringRule? existing;

  @override
  ConsumerState<EditRecurringScreen> createState() => _EditRecurringScreenState();
}

class _EditRecurringScreenState extends ConsumerState<EditRecurringScreen> {
  late TransactionKind _kind;
  late final TextEditingController _amountCtrl;
  late final TextEditingController _titleCtrl;
  String? _sourceSubId; // for income, this holds the destination account
  String? _destSubId;
  String? _tagId;
  late RecurringInterval _interval;
  late int _anchorDay;
  late RecurringMode _mode;
  bool _saving = false;

  bool get _isEditing => widget.existing != null;
  bool get _isTransfer => _kind == TransactionKind.transfer;
  bool get _isIncome => _kind == TransactionKind.income;
  bool get _hasDay =>
      _interval == RecurringInterval.monthly || _interval == RecurringInterval.yearly;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _kind = e?.kind ?? TransactionKind.expense;
    _amountCtrl = TextEditingController(
        text: e == null ? '' : (e.amountMinor ~/ 100).toString());
    _titleCtrl = TextEditingController(text: e?.title ?? '');
    _tagId = e?.tagId;
    _interval = e?.interval ?? RecurringInterval.monthly;
    _anchorDay = e?.anchorDay ?? 1;
    _mode = e?.mode ?? RecurringMode.automatic;
    if (e != null) {
      _sourceSubId =
          _isIncome ? e.destination?.subAccountId : e.source?.subAccountId;
      _destSubId = e.destination?.subAccountId;
    }
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _titleCtrl.dispose();
    super.dispose();
  }

  int get _amountRupees => int.tryParse(_amountCtrl.text.trim()) ?? 0;

  bool get _canSave {
    if (_saving || _amountRupees <= 0) return false;
    if (_sourceSubId == null) return false;
    if (_isTransfer && (_destSubId == null || _destSubId == _sourceSubId)) {
      return false;
    }
    return true;
  }

  SubAccount? _firstAssetSub(LedgerRepository repo) {
    for (final a in repo.accounts) {
      if (a.isLiability) continue;
      final subs = repo.subsOf(a.id);
      if (subs.isNotEmpty) return subs.first;
    }
    return repo.subAccounts.firstOrNull;
  }

  void _ensureDefaults(LedgerRepository repo) {
    _sourceSubId ??= _firstAssetSub(repo)?.id;
  }

  String _subLabel(LedgerRepository repo, String? subId) {
    final sub = repo.subById(subId);
    if (sub == null) return 'Select account';
    return '${repo.accountById(sub.accountId)?.name ?? ''} · ${sub.name}';
  }

  AccountRef? _ref(LedgerRepository repo, String? subId) {
    final sub = repo.subById(subId);
    if (sub == null) return null;
    return AccountRef(
        accountId: sub.accountId, subAccountId: sub.id, label: _subLabel(repo, subId));
  }

  Future<void> _pickAccount(LedgerRepository repo, {required bool isDest}) async {
    final items = [
      for (final a in repo.accounts)
        for (final s in repo.subsOf(a.id))
          PickerItem(
              id: s.id,
              label: '${a.name} · ${s.name}',
              meta: a.type.label,
              glyph: a.initial,
              tone: a.colorTone),
    ];
    final picked = await showPickerSheet(context,
        title: isDest ? 'Choose destination' : 'Choose account',
        searchHint: 'Search accounts',
        items: items,
        selectedId: isDest ? _destSubId : _sourceSubId);
    if (picked != null) {
      setState(() => isDest ? _destSubId = picked : _sourceSubId = picked);
    }
  }

  Future<void> _pickTag(LedgerRepository repo) async {
    final items = [
      for (final t in repo.tags)
        PickerItem(id: t.id, label: t.name, glyph: t.glyph, tone: t.colorTone),
    ];
    final picked = await showPickerSheet(context,
        title: 'Choose a tag',
        searchHint: 'Search tags',
        items: items,
        selectedId: _tagId,
        createNoun: 'tag',
        onCreate: (name) async {
          final w = ref.read(tagWriterProvider);
          if (w == null || name.trim().isEmpty) return null;
          return w.create(Tag(id: '', name: name.trim()));
        });
    if (picked != null) setState(() => _tagId = picked);
  }

  Future<void> _pickInterval() async {
    const options = [
      RecurringInterval.daily,
      RecurringInterval.weekly,
      RecurringInterval.monthly,
      RecurringInterval.yearly,
    ];
    final picked = await showPickerSheet(context,
        title: 'Frequency',
        searchHint: 'Frequency',
        items: [for (final i in options) PickerItem(id: i.name, label: _intervalLabel(i))],
        selectedId: _interval.name);
    if (picked != null) {
      setState(() => _interval = RecurringInterval.values.byName(picked));
    }
  }

  Future<void> _pickDay() async {
    final picked = await showPickerSheet(context,
        title: 'Day of month',
        searchHint: 'Day',
        items: [
          for (var d = 1; d <= 31; d++)
            PickerItem(id: '$d', label: _ordinal(d), meta: d >= 29 ? 'Falls back on shorter months' : ''),
        ],
        selectedId: '$_anchorDay');
    if (picked != null) setState(() => _anchorDay = int.parse(picked));
  }

  Future<void> _save(LedgerRepository repo) async {
    final writer = ref.read(recurringWriterProvider);
    if (writer == null) {
      _snack("Not signed in — can't save yet.");
      return;
    }
    final source = _isIncome ? null : _ref(repo, _sourceSubId);
    final dest = _isIncome ? _ref(repo, _sourceSubId) : (_isTransfer ? _ref(repo, _destSubId) : null);
    final routeLabel = _routeLabel(repo, source, dest);
    final e = widget.existing;

    // Recompute the next occurrence for a new rule, or when the schedule changed.
    final scheduleChanged = e == null ||
        e.interval != _interval ||
        e.anchorDay != _anchorDay;
    final next = scheduleChanged
        ? firstFutureOccurrence(recurrenceToday(), _interval, _anchorDay)
        : e.nextOccurrence;

    final rule = RecurringRule(
      id: e?.id ?? '',
      kind: _kind,
      title: _titleCtrl.text.trim().isEmpty ? _kind.label : _titleCtrl.text.trim(),
      amountMinor: Money.fromMajor(_amountRupees).minorUnits,
      tagId: _isTransfer ? null : _tagId,
      source: source,
      destination: dest,
      interval: _interval,
      anchorDay: _anchorDay,
      nextOccurrence: next,
      lastGeneratedAt: e?.lastGeneratedAt,
      endDate: e?.endDate,
      mode: _mode,
      state: RecurringState.enabled,
      reviewState: _mode == RecurringMode.reviewBeforeAdding
          ? RecurrenceReviewState.review
          : RecurrenceReviewState.auto,
      routeLabel: routeLabel,
    );

    setState(() => _saving = true);
    try {
      if (e == null) {
        await writer.create(rule);
      } else {
        await writer.update(rule);
      }
      if (mounted) {
        _snack(_isEditing ? 'Schedule updated' : 'Schedule created');
        _close();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        _snack("Couldn't save — nothing was written.");
      }
    }
  }

  String _routeLabel(LedgerRepository repo, AccountRef? source, AccountRef? dest) {
    final from = source?.label ?? dest?.label ?? '';
    if (_isTransfer) return '$from → ${dest?.label ?? ''}';
    if (_isIncome) return 'income → ${dest?.label ?? ''}';
    return '$from → expense';
  }

  /// Pop if there's a back stack, else fall back to home (robust when this
  /// screen is opened as a deep-link root).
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
    _ensureDefaults(repo);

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
                  child: Text(_isEditing ? 'Edit schedule' : 'New schedule',
                      textAlign: TextAlign.center, style: AppType.sans(15, weight: FontWeight.w600))),
              GestureDetector(
                onTap: _canSave ? () => _save(repo) : null,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: _canSave ? AppColors.green : AppColors.fillStrong,
                      borderRadius: BorderRadius.circular(10)),
                  child: _saving
                      ? const SizedBox(
                          width: 15, height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFEAF3EC)))
                      : Text('Save',
                          style: AppType.sans(13,
                              weight: FontWeight.w600,
                              color: _canSave ? AppColors.textOnInk : AppColors.textQuaternary)),
                ),
              ),
            ]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 6, Insets.xl, 40),
              children: [
                // Kind segments.
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                      color: AppColors.fillStrong, borderRadius: BorderRadius.circular(Radii.button)),
                  child: Row(children: [
                    for (final t in const [
                      TransactionKind.expense,
                      TransactionKind.income,
                      TransactionKind.transfer
                    ])
                      Expanded(child: _segment(t)),
                  ]),
                ),
                const SizedBox(height: 14),
                _card([
                  _fieldRow('Amount', child: TextField(
                    controller: _amountCtrl,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => setState(() {}),
                    style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true),
                    cursorColor: AppColors.green,
                    decoration: InputDecoration(
                        isDense: true, border: InputBorder.none,
                        prefixText: '₹ ',
                        hintText: '0',
                        hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary)),
                  )),
                  _divider(),
                  _fieldRow('Title', child: TextField(
                    controller: _titleCtrl,
                    style: AppType.sans(13.5, weight: FontWeight.w500),
                    cursorColor: AppColors.green,
                    decoration: InputDecoration(
                        isDense: true, border: InputBorder.none,
                        hintText: _isTransfer ? 'e.g. SIP — Nifty 50' : 'e.g. Rent',
                        hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary)),
                  )),
                  _divider(),
                  _navRow(_isIncome ? 'To' : 'From', _subLabel(repo, _sourceSubId),
                      () => _pickAccount(repo, isDest: false)),
                  if (_isTransfer) ...[
                    _divider(),
                    _navRow('To', _subLabel(repo, _destSubId), () => _pickAccount(repo, isDest: true)),
                  ],
                  if (!_isTransfer) ...[
                    _divider(),
                    _navRow('Tag', _tagId == null ? 'Uncategorized' : (repo.tagById(_tagId)?.name ?? 'Uncategorized'),
                        () => _pickTag(repo)),
                  ],
                ]),
                const SizedBox(height: 14),
                _card([
                  _navRow('Frequency', _intervalLabel(_interval), _pickInterval),
                  if (_hasDay) ...[
                    _divider(),
                    _navRow('Day of month', _ordinal(_anchorDay), _pickDay),
                  ],
                  _divider(),
                  _modeRow(),
                ]),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _segment(TransactionKind t) {
    final on = _kind == t;
    return GestureDetector(
      onTap: () => setState(() => _kind = t),
      child: Container(
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? AppColors.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(t.label,
            style: AppType.sans(12.5,
                weight: FontWeight.w600, color: on ? AppColors.textPrimary : AppColors.textSecondary)),
      ),
    );
  }

  Widget _card(List<Widget> children) => Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.card),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Column(children: children),
      );

  Widget _divider() => const Divider(height: 1, thickness: 1, color: AppColors.hairline);

  Widget _fieldRow(String label, {required Widget child}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(children: [
          SizedBox(width: 88, child: Text(label, style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
          Expanded(child: child),
        ]),
      );

  Widget _navRow(String label, String value, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(children: [
            SizedBox(width: 88, child: Text(label, style: AppType.label.copyWith(fontWeight: FontWeight.w500))),
            Expanded(child: Text(value, style: AppType.sans(13.5, weight: FontWeight.w500))),
            const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
          ]),
        ),
      );

  Widget _modeRow() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Add automatically', style: AppType.sans(13.5, weight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text(
                  _mode == RecurringMode.automatic
                      ? 'Entries are created on their due date.'
                      : 'You will be asked to confirm each entry.',
                  style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
            ]),
          ),
          Switch.adaptive(
            value: _mode == RecurringMode.automatic,
            activeTrackColor: AppColors.green,
            onChanged: (v) => setState(() =>
                _mode = v ? RecurringMode.automatic : RecurringMode.reviewBeforeAdding),
          ),
        ]),
      );

  static String _intervalLabel(RecurringInterval i) => switch (i) {
        RecurringInterval.daily => 'Daily',
        RecurringInterval.weekly => 'Weekly',
        RecurringInterval.monthly => 'Monthly',
        RecurringInterval.yearly => 'Yearly',
        RecurringInterval.custom => 'Custom',
      };

  static String _ordinal(int d) {
    if (d >= 11 && d <= 13) return '${d}th';
    return switch (d % 10) { 1 => '${d}st', 2 => '${d}nd', 3 => '${d}rd', _ => '${d}th' };
  }
}
