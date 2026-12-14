import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/money/money.dart';
import '../core/money/money_formatter.dart';
import '../core/theme/app_colors.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';
import '../data/firestore/transaction_search.dart';
import '../data/ledger_repository.dart';
import '../domain/txn_filters.dart';
import 'common.dart';
import 'sheets.dart';

/// The filter sheet Activity and Insights share. [fields] decides which rows
/// render — Insights has no use for an amount band or the row-level flags.
///
/// Returns the chosen filters, or null when dismissed.
Future<TxnFilters?> showTxnFilterSheet(
  BuildContext context, {
  required TxnFilters initial,
  required LedgerRepository repo,
  Set<FilterField> fields = kAllFilterFields,
}) =>
    showModalBottomSheet<TxnFilters>(
      context: context,
      backgroundColor: AppColors.canvas,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (_) =>
          _FilterSheet(initial: initial, repo: repo, fields: fields),
    );

/// Sort order, in its own sheet. It used to sit inside the filter sheet, which
/// made "how is this ranked" and "what is in the list" one decision — they are
/// not, and burying sort under a Filters button hid it.
Future<TxnSort?> showSortSheet(BuildContext context, TxnSort current) =>
    showModalBottomSheet<TxnSort>(
      context: context,
      backgroundColor: AppColors.canvas,
      shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Insets.xl, 16, Insets.xl, 12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                  child: Text('Sort',
                      style: AppType.sans(16, weight: FontWeight.w600))),
            ]),
            const SizedBox(height: 4),
            for (final s in TxnSort.values)
              _SortOption(
                label: s.label,
                selected: current == s,
                onTap: () => Navigator.pop(ctx, s),
              ),
          ]),
        ),
      ),
    );

/// The chip that opens the filter sheet — the primary filter affordance on both
/// screens. It lives in the horizontal chip row rather than the top-right corner
/// so it is inside thumb reach, and carries its own clear so wiping the filters
/// never needs the sheet.
class FiltersChip extends StatelessWidget {
  const FiltersChip(
      {super.key,
      required this.count,
      required this.onTap,
      required this.onClear});

  /// Active criteria; 0 renders the chip unselected and hides the clear.
  final int count;
  final VoidCallback onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final on = count > 0;
    return Semantics(
      button: true,
      label: on ? 'Filters, $count active' : 'Filters',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 32,
          padding: EdgeInsets.only(left: 11, right: on ? 5 : 11),
          decoration: BoxDecoration(
            color: on ? AppColors.inkCard : AppColors.surface,
            borderRadius: BorderRadius.circular(9),
            border: on ? null : Border.all(color: AppColors.hairlineStrong),
          ),
          child: Row(children: [
            Icon(Icons.tune,
                size: 15,
                color: on ? AppColors.textOnInk : AppColors.neutralFg),
            const SizedBox(width: 5),
            Text(on ? 'Filters · $count' : 'Filters',
                style: AppType.sans(12.5,
                    weight: FontWeight.w500,
                    color: on ? AppColors.textOnInk : AppColors.neutralFg)),
            if (on)
              Semantics(
                button: true,
                label: 'Clear all filters',
                child: GestureDetector(
                  key: const Key('clearFilters'),
                  onTap: onClear,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Icon(Icons.close, size: 14, color: AppColors.textOnInk),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Bottom sheet of filter criteria. Pops [TxnFilters] on Apply, null when
/// dismissed.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet(
      {required this.initial, required this.repo, required this.fields});
  final TxnFilters initial;
  final LedgerRepository repo;
  final Set<FilterField> fields;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late DateTimeRange? _range = widget.initial.range;
  late String? _accountId = widget.initial.accountId;
  late String? _tagId = widget.initial.tagId;
  late bool _uncategorizedOnly = widget.initial.uncategorizedOnly;
  late bool _recurringOnly = widget.initial.recurringOnly;
  late bool _sharedOnly = widget.initial.sharedOnly;
  late final TextEditingController _minCtrl = TextEditingController(
      text: widget.initial.minMinor == null
          ? ''
          : '${widget.initial.minMinor! ~/ 100}');
  late final TextEditingController _maxCtrl = TextEditingController(
      text: widget.initial.maxMinor == null
          ? ''
          : '${widget.initial.maxMinor! ~/ 100}');

  @override
  void dispose() {
    _minCtrl.dispose();
    _maxCtrl.dispose();
    super.dispose();
  }

  bool has(FilterField f) => widget.fields.contains(f);

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _range,
    );
    if (picked != null) setState(() => _range = picked);
  }

  Future<void> _pickAccount() async {
    final picked = await showPickerSheet(
      context,
      title: 'Filter by account',
      searchHint: 'Search accounts',
      items: [
        for (final a in widget.repo.accounts)
          PickerItem(
              id: a.id,
              label: a.name,
              meta: a.type.label,
              glyph: a.initial,
              tone: a.colorTone),
      ],
      selectedId: _accountId,
    );
    if (picked != null) setState(() => _accountId = picked);
  }

  Future<void> _pickTag() async {
    final picked = await showPickerSheet(
      context,
      title: 'Filter by tag',
      searchHint: 'Search tags',
      items: [
        for (final t in widget.repo.tags)
          PickerItem(id: t.id, label: t.name, glyph: t.glyph, tone: t.colorTone),
      ],
      selectedId: _tagId,
    );
    if (picked != null) setState(() => _tagId = picked);
  }

  void _apply() {
    final min = int.tryParse(_minCtrl.text.trim());
    final max = int.tryParse(_maxCtrl.text.trim());
    Navigator.pop(
      context,
      TxnFilters(
        range: _range,
        accountId: _accountId,
        tagId: _tagId,
        minMinor: min == null ? null : min * 100,
        maxMinor: max == null ? null : max * 100,
        uncategorizedOnly: _uncategorizedOnly,
        recurringOnly: _recurringOnly,
        sharedOnly: _sharedOnly,
      ),
    );
  }

  void _reset() {
    setState(() {
      _range = null;
      _accountId = null;
      _tagId = null;
      _uncategorizedOnly = false;
      _recurringOnly = false;
      _sharedOnly = false;
      _minCtrl.clear();
      _maxCtrl.clear();
    });
  }

  /// A live count of what Apply would commit, so the button says what it does.
  int get _pending => TxnFilters(
        range: _range,
        accountId: _accountId,
        tagId: _tagId,
        minMinor: int.tryParse(_minCtrl.text.trim()),
        maxMinor: int.tryParse(_maxCtrl.text.trim()),
        uncategorizedOnly: _uncategorizedOnly,
        recurringOnly: _recurringOnly,
        sharedOnly: _sharedOnly,
      ).activeCount;

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    return SafeArea(
      child: ConstrainedBox(
        // With `isScrollControlled` a sheet taller than the screen runs off the
        // top — the title ended up behind the status bar. Cap the sheet and
        // scroll the criteria inside it, so the header and Apply stay reachable
        // however long the list of filters gets.
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 16, Insets.xl, 0),
                child: Row(children: [
                  Expanded(
                      child: Text('Filters',
                          style: AppType.sans(16, weight: FontWeight.w600))),
                  GestureDetector(
                    key: const Key('filterSheetReset'),
                    onTap: _reset,
                    child: Text('Reset',
                        style: AppType.sans(13,
                            weight: FontWeight.w600,
                            color: AppColors.terracotta)),
                  ),
                ]),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Padding(
                    padding:
                        const EdgeInsets.fromLTRB(Insets.xl, 12, Insets.xl, 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (has(FilterField.dateRange)) ...[
                          // Presets first: picking a window is the filter people
                          // actually reach for, and the calendar is the fallback
                          // rather than the front door.
                          SizedBox(
                            height: 32,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                for (final p in RangePreset.values) ...[
                                  LedgerChip(p.label,
                                      selected:
                                          RangePreset.of(_range) == p,
                                      onTap: () => setState(
                                          () => _range = p.range())),
                                  const SizedBox(width: 7),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 9),
                          _PickRow(
                            label: 'Custom range',
                            value: _range == null
                                ? null
                                : '${_d(_range!.start)} – ${_d(_range!.end)}',
                            placeholder: 'Any dates',
                            onTap: _pickRange,
                            onClear: _range == null
                                ? null
                                : () => setState(() => _range = null),
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (has(FilterField.account)) ...[
                          _PickRow(
                            label: 'Account',
                            value: _accountId == null
                                ? null
                                : repo.accountById(_accountId!)?.name,
                            placeholder: 'Any account',
                            onTap: _pickAccount,
                            onClear: _accountId == null
                                ? null
                                : () => setState(() => _accountId = null),
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (has(FilterField.tag)) ...[
                          _PickRow(
                            label: 'Tag',
                            value: _tagId == null
                                ? null
                                : repo.tagById(_tagId!)?.name,
                            placeholder: 'Any tag',
                            onTap: _pickTag,
                            onClear: _tagId == null
                                ? null
                                : () => setState(() => _tagId = null),
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (has(FilterField.amount))
                          Row(children: [
                            Expanded(
                                child: _AmountField(
                                    label: 'Min amount (${MoneyFormatter.ledgerSymbol})',
                                    controller: _minCtrl)),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _AmountField(
                                    label: 'Max amount (${MoneyFormatter.ledgerSymbol})',
                                    controller: _maxCtrl)),
                          ]),
                        if (has(FilterField.flags)) ...[
                          const SizedBox(height: 12),
                          Text('ONLY SHOW', style: AppType.overline),
                          _ToggleRow(
                            label: 'Uncategorized',
                            hint: 'Entries with no tag yet',
                            value: _uncategorizedOnly,
                            onChanged: (v) =>
                                setState(() => _uncategorizedOnly = v),
                          ),
                          _ToggleRow(
                            label: 'Split with a friend',
                            hint: 'Anything tied to a shared expense',
                            value: _sharedOnly,
                            onChanged: (v) => setState(() => _sharedOnly = v),
                          ),
                          _ToggleRow(
                            label: 'From a recurring rule',
                            hint: 'Auto-generated occurrences',
                            value: _recurringOnly,
                            onChanged: (v) => setState(() => _recurringOnly = v),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 12, Insets.xl, 20),
                child: GestureDetector(
                  onTap: _apply,
                  child: Container(
                    key: const Key('filterSheetApply'),
                    height: 46,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: AppColors.inkCard,
                        borderRadius: BorderRadius.circular(Radii.button)),
                    child: Text(
                        _pending == 0
                            ? 'Show everything'
                            : 'Apply · $_pending',
                        style: AppType.sans(13.5,
                            weight: FontWeight.w600,
                            color: AppColors.textOnInk)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _d(DateTime d) {
  const m = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}

/// A one-line description of [f], for the screen to show under its chips.
String filterSummary(TxnFilters f, LedgerRepository repo) {
  final parts = <String>[];
  final range = f.range;
  if (range != null) {
    parts.add(RangePreset.of(range)?.label ??
        '${_d(range.start)} – ${_d(range.end)}');
  }
  if (f.accountId != null) {
    parts.add(repo.accountById(f.accountId!)?.name ?? 'Account');
  }
  if (f.tagId != null) parts.add(repo.tagById(f.tagId!)?.name ?? 'Tag');
  if (f.minMinor != null) {
    parts.add('≥ ${MoneyFormatter.magnitude(Money(f.minMinor!))}');
  }
  if (f.maxMinor != null) {
    parts.add('≤ ${MoneyFormatter.magnitude(Money(f.maxMinor!))}');
  }
  if (f.uncategorizedOnly) parts.add('Uncategorized');
  if (f.sharedOnly) parts.add('Split with a friend');
  if (f.recurringOnly) parts.add('Recurring');
  return parts.join(' · ');
}

/// One tappable filter row with an optional clear affordance.
class _PickRow extends StatelessWidget {
  const _PickRow(
      {required this.label,
      required this.value,
      required this.placeholder,
      required this.onTap,
      this.onClear});
  final String label;
  final String? value;
  final String placeholder;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Radii.field),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Row(children: [
          SizedBox(
              width: 88,
              child: Text(label,
                  style: AppType.sans(11, color: AppColors.textTertiary))),
          Expanded(
            child: Text(value ?? placeholder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.sans(13,
                    weight: FontWeight.w500,
                    color: value == null
                        ? AppColors.textQuaternary
                        : AppColors.textPrimary)),
          ),
          if (onClear != null)
            GestureDetector(
              onTap: onClear,
              child: const Padding(
                padding: EdgeInsets.only(left: 8),
                child:
                    Icon(Icons.close, size: 15, color: AppColors.textQuaternary),
              ),
            ),
        ]),
      ),
    );
  }
}

class _AmountField extends StatelessWidget {
  const _AmountField({required this.label, required this.controller});
  final String label;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(Radii.field),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: AppType.sans(10.5, color: AppColors.textTertiary)),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true),
          cursorColor: AppColors.green,
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.only(top: 3, bottom: 3),
            border: InputBorder.none,
            hintText: 'Any',
            hintStyle: AppType.sans(13.5, color: AppColors.textQuaternary),
          ),
        ),
      ]),
    );
  }
}

/// A labelled on/off filter row with a one-line explanation of what it does.
class _ToggleRow extends StatelessWidget {
  const _ToggleRow(
      {required this.label,
      required this.hint,
      required this.value,
      required this.onChanged});
  final String label;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: AppType.sans(13.5, weight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text(hint, style: AppType.sans(11, color: AppColors.textTertiary)),
            ]),
          ),
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
            activeTrackColor: AppColors.green,
          ),
        ]),
      ),
    );
  }
}

class _SortOption extends StatelessWidget {
  const _SortOption(
      {required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(children: [
          Expanded(
              child:
                  Text(label, style: AppType.sans(14, weight: FontWeight.w500))),
          if (selected)
            const Icon(Icons.check, size: 18, color: AppColors.green),
        ]),
      ),
    );
  }
}
