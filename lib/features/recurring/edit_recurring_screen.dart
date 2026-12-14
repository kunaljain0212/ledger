import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/firestore/shared_writer.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/account.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../../domain/models/tag.dart';
import '../../domain/recurrence.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/shared/split_math.dart';
import '../../widgets/async.dart';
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

  /// Flipped on the first Save press with an invalid field, so the form stays
  /// quiet until the user has actually asked to save.
  bool _showErrors = false;

  // Shared-expense split (expense kind only). When [_shared] is on, each
  // occurrence generates a shared expense with [_connectionId] instead of a
  // plain entry; the "From" account becomes the payer account.
  bool _shared = false;
  String? _connectionId;
  SplitMethod _splitMethod = SplitMethod.equal;
  int _weightMe = 1;
  int _weightFriend = 1;
  bool _payerIncluded = true;
  late final TextEditingController _exactMe;
  late final TextEditingController _exactFriend;
  bool _sharedLoaded = false; // one-shot hydrate of split state when editing

  bool get _isEditing => widget.existing != null;
  bool get _isTransfer => _kind == TransactionKind.transfer;
  bool get _isIncome => _kind == TransactionKind.income;
  bool get _isExpense => _kind == TransactionKind.expense;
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
    _exactMe = TextEditingController();
    _exactFriend = TextEditingController();
    _shared = e?.isShared ?? false;
    _connectionId = e?.connectionId;
    _splitMethod = e?.splitMethod ?? SplitMethod.equal;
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
    _exactMe.dispose();
    _exactFriend.dispose();
    super.dispose();
  }

  /// One-shot rebuild of per-participant weights/exacts from a shared rule being
  /// edited, once [me]'s uid is known (needed to tell "me" from the friend).
  void _hydrateShared(SharedUser me) {
    if (_sharedLoaded) return;
    _sharedLoaded = true;
    final parts = widget.existing?.splitParticipants ?? const [];
    if (parts.isEmpty) return;
    _payerIncluded = parts.any((p) => p.uid == me.uid);
    for (final p in parts) {
      final mine = p.uid == me.uid;
      if (mine) {
        _weightMe = p.weight;
        if (p.exactMinor > 0) _exactMe.text = (p.exactMinor / 100).toString();
      } else {
        _weightFriend = p.weight;
        if (p.exactMinor > 0) _exactFriend.text = (p.exactMinor / 100).toString();
      }
    }
  }

  int _exactMinor(TextEditingController c) {
    final v = double.tryParse(c.text.trim());
    return v == null ? 0 : Money.fromMajor(v).minorUnits;
  }

  /// Split rows for the current amount/method — always [me] (if included) then
  /// the friend, matching the shared-writer's participant ordering.
  List<SplitParticipant> _splitParticipants(String meUid, String friendUid) => [
        if (_payerIncluded)
          SplitParticipant(meUid, weight: _weightMe, exactMinor: _exactMinor(_exactMe)),
        SplitParticipant(friendUid, weight: _weightFriend, exactMinor: _exactMinor(_exactFriend)),
      ];

  int get _amountRupees => int.tryParse(_amountCtrl.text.trim()) ?? 0;

  /// Per-field problems keyed by row. Recomputed on every build, so a message
  /// disappears the moment its field is fixed.
  Map<String, String> _errors(Connection? conn, bool splitOk) {
    final e = <String, String>{};
    if (_amountRupees <= 0) e['amount'] = 'Enter an amount above ${MoneyFormatter.ledgerSymbol}0.';
    if (_sourceSubId == null) {
      e['source'] = _isIncome ? 'Choose where the money lands.' : 'Choose an account.';
    }
    if (_isTransfer) {
      if (_destSubId == null) {
        e['dest'] = 'Choose a destination account.';
      } else if (_destSubId == _sourceSubId) {
        e['dest'] = 'Pick an account different from the source.';
      }
    }
    if (_isExpense && _shared) {
      if (conn == null) {
        e['friend'] = 'Choose the friend to split with.';
      } else if (!splitOk) {
        e['split'] = _splitMethod == SplitMethod.exact
            ? 'Exact shares must add up to the amount.'
            : 'Everyone included needs a share above ${MoneyFormatter.ledgerSymbol}0.';
      }
    }
    return e;
  }

  /// Split-specific validity (exact rows sum to the total; every non-payer share
  /// is strictly positive). Mirrors the add-shared-expense validator.
  bool _splitValid(SplitResult result, String meUid, int remaining) {
    if (_splitMethod == SplitMethod.exact && remaining != 0) return false;
    if (zeroNonPayerShares(result, meUid).isNotEmpty) return false;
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
    final sharedOn = _isExpense && _shared && _connectionId != null;
    final source = _isIncome ? null : _ref(repo, _sourceSubId);
    final dest = _isIncome ? _ref(repo, _sourceSubId) : (_isTransfer ? _ref(repo, _destSubId) : null);
    final e = widget.existing;

    // Shared rules are automatic-only (the review card can't create a shared
    // expense) — force it, so a leftover review flag never blocks generation.
    final mode = sharedOn ? RecurringMode.automatic : _mode;

    List<SplitParticipant> splitParticipants = const [];
    String routeLabel;
    if (sharedOn) {
      final me = ref.read(sharedUserProvider);
      final conn = ref
          .read(sharedLedgerProvider)
          .valueOrNull
          ?.connections
          .where((c) => c.id == _connectionId)
          .firstOrNull;
      if (me == null || conn == null) {
        _snack("Couldn't load your friend — try again.");
        return;
      }
      final friendUid = conn.otherUid(me.uid);
      splitParticipants = _splitParticipants(me.uid, friendUid);
      routeLabel = 'Split with ${conn.displayName(friendUid)} · ${source?.label ?? ''}';
    } else {
      routeLabel = _routeLabel(repo, source, dest);
    }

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
      mode: mode,
      state: RecurringState.enabled,
      reviewState: mode == RecurringMode.reviewBeforeAdding
          ? RecurrenceReviewState.review
          : RecurrenceReviewState.auto,
      routeLabel: routeLabel,
      connectionId: sharedOn ? _connectionId : null,
      splitMethod: sharedOn ? _splitMethod : null,
      splitParticipants: splitParticipants,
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

    // Shared-split context (expense only). `me`/connections come from Friends.
    final me = ref.watch(sharedUserProvider);
    final connections =
        ref.watch(sharedLedgerProvider).valueOrNull?.connections ?? const <Connection>[];
    if (_shared && _connectionId == null && connections.length == 1) {
      _connectionId = connections.first.id; // default to the only friend
    }
    final conn = _connectionId == null
        ? null
        : connections.where((c) => c.id == _connectionId).firstOrNull;
    final totalMinor = Money.fromMajor(_amountRupees).minorUnits;
    String? friendUid;
    SplitResult? split;
    var remaining = 0;
    var splitOk = true;
    if (_shared && me != null && conn != null) {
      _hydrateShared(me);
      friendUid = conn.otherUid(me.uid);
      final parts = _splitParticipants(me.uid, friendUid);
      split = computeShares(
          totalMinor: totalMinor, method: _splitMethod, participants: parts, payerId: me.uid);
      remaining = remainingFor(totalMinor, parts);
      splitOk = _splitValid(split, me.uid, remaining);
    }
    final errors = _errors(conn, splitOk);
    final shown = _showErrors ? errors : const <String, String>{};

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
              // Save stays tappable even when invalid — pressing it reveals
              // which field is at fault instead of silently doing nothing.
              GestureDetector(
                onTap: _saving
                    ? null
                    : () => errors.isEmpty
                        ? _save(repo)
                        : setState(() => _showErrors = true),
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: AppColors.green, borderRadius: BorderRadius.circular(10)),
                  child: _saving
                      ? const SizedBox(
                          width: 15, height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFEAF3EC)))
                      : Text('Save',
                          style: AppType.sans(13,
                              weight: FontWeight.w600, color: AppColors.textOnInk)),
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
                  _fieldRow('Amount', error: shown['amount'], child: TextField(
                    controller: _amountCtrl,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => setState(() {}),
                    style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true),
                    cursorColor: AppColors.green,
                    decoration: InputDecoration(
                        isDense: true, border: InputBorder.none,
                        prefixText: '${MoneyFormatter.ledgerSymbol} ',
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
                  _navRow(_isIncome ? 'To' : (_isExpense && _shared ? 'Pay from' : 'From'),
                      _subLabel(repo, _sourceSubId),
                      () => _pickAccount(repo, isDest: false),
                      error: shown['source'], loading: !repo.loaded),
                  if (_isTransfer) ...[
                    _divider(),
                    _navRow('To', _subLabel(repo, _destSubId), () => _pickAccount(repo, isDest: true),
                        error: shown['dest'], loading: !repo.loaded),
                  ],
                  if (!_isTransfer) ...[
                    _divider(),
                    _navRow('Tag', _tagId == null ? 'Uncategorized' : (repo.tagById(_tagId)?.name ?? 'Uncategorized'),
                        () => _pickTag(repo), loading: !repo.loaded),
                  ],
                ]),
                if (_isExpense) ...[
                  const SizedBox(height: 14),
                  _sharedCard(me, connections, conn, friendUid, split, remaining, shown),
                ],
                const SizedBox(height: 14),
                _card([
                  _navRow('Frequency', _intervalLabel(_interval), _pickInterval),
                  if (_hasDay) ...[
                    _divider(),
                    _navRow('Day of month', _ordinal(_anchorDay), _pickDay),
                  ],
                  if (!(_isExpense && _shared)) ...[
                    _divider(),
                    _modeRow(),
                  ],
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

  /// Row label, tinted when [error] is set so the offending field is obvious.
  Widget _rowLabel(String label, String? error) => SizedBox(
        width: 88,
        child: Text(label,
            style: AppType.label.copyWith(
                fontWeight: FontWeight.w500,
                color: error == null ? null : AppColors.terracottaText)),
      );

  Widget _errorText(String message) => Padding(
        padding: const EdgeInsets.only(left: 88, top: 2),
        child: Text(message,
            style: AppType.sans(11, height: 1.3, color: AppColors.terracottaText)),
      );

  Widget _fieldRow(String label, {required Widget child, String? error}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            _rowLabel(label, error),
            Expanded(child: child),
          ]),
          if (error != null) _errorText(error),
        ]),
      );

  Widget _navRow(String label, String value, VoidCallback onTap,
          {String? error, bool loading = false}) =>
      InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              _rowLabel(label, error),
              // Shimmer rather than a stand-in "Select account" while the
              // ledger's accounts are still arriving.
              Expanded(
                child: loading
                    ? const Align(
                        alignment: Alignment.centerLeft,
                        child: ShimmerBox(width: 140, height: 13))
                    : Text(value, style: AppType.sans(13.5, weight: FontWeight.w500)),
              ),
              const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC6C9BE)),
            ]),
            if (error != null) _errorText(error),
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

  Widget _sharedCard(SharedUser? me, List<Connection> connections, Connection? conn,
      String? friendUid, SplitResult? split, int remaining, Map<String, String> shown) {
    final canShare = me != null && connections.isNotEmpty;
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Split with a friend', style: AppType.sans(13.5, weight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text(
                  canShare
                      ? 'Each entry is booked as a shared expense.'
                      : 'Add a friend in Friends to split recurring expenses.',
                  style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
            ]),
          ),
          Switch.adaptive(
            key: const Key('shared-toggle'),
            value: _shared && canShare,
            activeTrackColor: AppColors.green,
            onChanged: canShare
                ? (v) => setState(() {
                      _shared = v;
                      if (v && _connectionId == null && connections.length == 1) {
                        _connectionId = connections.first.id;
                      }
                    })
                : null,
          ),
        ]),
      ),
    ];

    if (_shared && canShare) {
      children.add(_divider());
      final friendName = conn == null || friendUid == null ? 'Choose friend' : conn.displayName(friendUid);
      children.add(_navRow('With', friendName, () => _pickFriend(me, connections),
          error: shown['friend']));
      if (conn != null && friendUid != null) {
        children.add(_divider());
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: _methodControl(),
        ));
        children.add(_splitRow('You', me.uid, split, _exactMe, () => _weightMe,
            (v) => setState(() => _weightMe = v),
            included: _payerIncluded));
        children.add(_divider());
        children.add(_splitRow(friendName, friendUid, split, _exactFriend,
            () => _weightFriend, (v) => setState(() => _weightFriend = v),
            included: true));
        children.add(_divider());
        children.add(SwitchListTile(
          value: !_payerIncluded,
          activeThumbColor: AppColors.green,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
          title: Text("I'm not part of this",
              style: AppType.sans(13, color: AppColors.textSecondary)),
          onChanged: (v) => setState(() => _payerIncluded = !v),
        ));
        final footer = _splitFooter(split, me.uid, remaining);
        if (footer != null) {
          children.add(Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 12),
            child: Text(footer.$1, style: AppType.sans(11.5, color: footer.$2)),
          ));
        }
      }
    }
    return _card(children);
  }

  Widget _methodControl() => Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
            color: AppColors.fillStrong, borderRadius: BorderRadius.circular(Radii.button)),
        child: Row(children: [
          for (final m in SplitMethod.values)
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _splitMethod = m),
                child: Container(
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _splitMethod == m ? AppColors.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(m.label,
                      style: AppType.sans(12.5,
                          weight: FontWeight.w500,
                          color: _splitMethod == m
                              ? AppColors.textPrimary
                              : AppColors.textSecondary)),
                ),
              ),
            ),
        ]),
      );

  Widget _splitRow(String name, String uid, SplitResult? split, TextEditingController exactCtrl,
      int Function() weight, ValueChanged<int> setWeight, {required bool included}) {
    final share = included ? (split?.shares[uid] ?? 0) : 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(children: [
        Expanded(child: Text(name, style: AppType.sans(13.5, weight: FontWeight.w500))),
        if (!included)
          Text('Not included', style: AppType.sans(12, color: AppColors.textQuaternary))
        else if (_splitMethod == SplitMethod.exact)
          SizedBox(
            width: 104,
            child: TextField(
              controller: exactCtrl,
              onChanged: (_) => setState(() {}),
              textAlign: TextAlign.right,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
              style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true),
              cursorColor: AppColors.green,
              decoration: InputDecoration(
                isDense: true,
                prefixText: MoneyFormatter.ledgerSymbol,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(9),
                    borderSide: const BorderSide(color: AppColors.hairline)),
              ),
            ),
          )
        else if (_splitMethod == SplitMethod.ratio)
          Row(children: [
            _stepBtn('−', () => setWeight((weight() - 1).clamp(1, 999))),
            SizedBox(width: 30,
                child: Text('${weight()}',
                    textAlign: TextAlign.center,
                    style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true))),
            _stepBtn('+', () => setWeight((weight() + 1).clamp(1, 999))),
            const SizedBox(width: 10),
            SizedBox(width: 78,
                child: Text(MoneyFormatter.magnitude(Money(share)),
                    textAlign: TextAlign.right,
                    style: AppType.sans(13.5, weight: FontWeight.w600, numeric: true))),
          ])
        else
          Text(MoneyFormatter.magnitude(Money(share)),
              style: AppType.sans(14, weight: FontWeight.w600, numeric: true)),
      ]),
    );
  }

  Widget _stepBtn(String glyph, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 26, height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: AppColors.fill, borderRadius: BorderRadius.circular(8)),
          child: Text(glyph, style: AppType.sans(15, weight: FontWeight.w600)),
        ),
      );

  /// Footer message + colour: unassigned/over for exact, else the rounding note.
  (String, Color)? _splitFooter(SplitResult? split, String meUid, int remaining) {
    if (split == null) return null;
    if (_splitMethod == SplitMethod.exact && remaining != 0) {
      final r = Money(remaining.abs());
      return (remaining > 0
          ? '${MoneyFormatter.magnitude(r)} left to assign'
          : '${MoneyFormatter.magnitude(r)} over', AppColors.amber);
    }
    if (split.remainderMinor != 0) {
      final r = Money(split.remainderMinor.abs());
      final who = split.remainderUid == meUid ? 'your' : "the friend's";
      return ('Rounding: +${MoneyFormatter.magnitude(r)} added to $who share',
          AppColors.textTertiary);
    }
    return null;
  }

  Future<void> _pickFriend(SharedUser me, List<Connection> connections) async {
    final picked = await showPickerSheet(context,
        title: 'Split with',
        searchHint: 'Search friends',
        items: [
          for (final c in connections)
            PickerItem(id: c.id, label: c.displayName(c.otherUid(me.uid))),
        ],
        selectedId: _connectionId);
    if (picked != null) setState(() => _connectionId = picked);
  }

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
