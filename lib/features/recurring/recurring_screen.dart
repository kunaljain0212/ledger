import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../data/recurring_catchup.dart';
import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/recurring_rule.dart';
import '../../domain/recurrence.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';
import '../../widgets/transaction_row.dart';

/// Recurring — templates that write real entries, with failure modes surfaced.
/// Reads the user's live `recurringRules` from Firestore; pause/resume/skip/end
/// actions persist via [RecurringWriter].
class RecurringScreen extends ConsumerWidget {
  const RecurringScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final rules = repo.recurringRules;
    final active = rules.where((r) => r.state != RecurringState.paused && r.state != RecurringState.ended).toList()
      ..sort((a, b) => a.nextOccurrence.compareTo(b.nextOccurrence));
    final paused = rules.where((r) => r.state == RecurringState.paused).toList();
    // Ended rules generate nothing, but they still exist as documents — listed
    // here so they can be deleted instead of lingering invisibly forever.
    final ended = rules.where((r) => r.state == RecurringState.ended).toList();
    final attention = rules.where((r) => r.state == RecurringState.attention).toList();
    final queue = reviewQueue(
      rules,
      {for (final t in repo.transactions) t.id},
      recurrenceToday(),
    );
    // Only real problems (a rule that threw or is blocked); intentional skips
    // (nothingDue / paused / review) stay out so the banner is silent when
    // everything's fine.
    final catchupProblems =
        ref.watch(lastCatchupReportProvider)?.problems ?? const [];

    final monthTotal = active
        .where((r) => r.kind != TransactionKind.transfer)
        .fold<int>(0, (s, r) => s + r.amountMinor);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 116),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Recurring', style: AppType.screenTitle)),
                  GestureDetector(
                    onTap: () => context.push('/recurring/edit'),
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 13),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: AppColors.inkCard, borderRadius: BorderRadius.circular(Radii.badge)),
                      child: Text('+ New',
                          style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.textOnInk)),
                    ),
                  ),
                ]),
                const SizedBox(height: 5),
                // Until the ledger has loaded these totals would read as a real
                // "₹0 across 0 schedules" — shimmer instead.
                if (!repo.loaded)
                  const ShimmerBox(width: 230, height: 12)
                else
                  Text(
                      '${MoneyFormatter.magnitude(Money(monthTotal))} scheduled across ${active.length} active schedule${active.length == 1 ? '' : 's'}.',
                      style: AppType.sans(12, height: 1.5, color: AppColors.textTertiary)),
              ]),
            ),
            if (catchupProblems.isNotEmpty) ...[
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: _CatchupProblemBanner(
                    problems: catchupProblems, rules: rules),
              ),
            ],
            if (attention.isNotEmpty) ...[
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: _AttentionBanner(rules: attention),
              ),
            ],
            if (queue.isNotEmpty) ...[
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('AWAITING REVIEW · ${queue.length}', style: AppType.overline),
                  const SizedBox(height: 9),
                  for (final item in queue) ...[
                    _ReviewCard(item: item, repo: repo, ref: ref),
                    const SizedBox(height: 9),
                  ],
                ]),
              ),
            ],
            const SizedBox(height: 20),
            if (!repo.loaded)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: Insets.xl),
                child: ShimmerRows(rows: 4),
              )
            else if (active.isEmpty && paused.isEmpty && ended.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: Insets.xl),
                child: _Empty(),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('UPCOMING', style: AppType.overline),
                  const SizedBox(height: 9),
                  for (final r in active) ...[
                    _RuleCard(rule: r, repo: repo, ref: ref),
                    const SizedBox(height: 9),
                  ],
                ]),
              ),
              if (paused.isNotEmpty) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('PAUSED · ${paused.length}', style: AppType.overline),
                    const SizedBox(height: 9),
                    for (final r in paused) _PausedRow(rule: r, ref: ref),
                  ]),
                ),
              ],
              if (ended.isNotEmpty) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('ENDED · ${ended.length}', style: AppType.overline),
                    const SizedBox(height: 9),
                    for (final r in ended)
                      _PausedRow(rule: r, ref: ref, resumable: false),
                  ]),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _RuleCard extends StatelessWidget {
  const _RuleCard({required this.rule, required this.repo, required this.ref});
  final RecurringRule rule;
  final dynamic repo;
  final WidgetRef ref;

  ({Color bg, Color fg, String glyph}) get _tone {
    if (rule.reviewState == RecurrenceReviewState.blocked) {
      return (bg: AppColors.terracottaTintBg, fg: AppColors.terracotta, glyph: '!');
    }
    final ks = KindStyle.of(rule.kind);
    return (bg: ks.bg, fg: ks.fg, glyph: rule.kind.glyph);
  }

  ({Color bg, Color fg, String label}) get _chip => switch (rule.reviewState) {
        RecurrenceReviewState.auto => (bg: AppColors.greenTintBg, fg: AppColors.green, label: 'Auto'),
        RecurrenceReviewState.review => (bg: AppColors.amberTintBg, fg: AppColors.amber, label: 'Review'),
        RecurrenceReviewState.blocked => (bg: AppColors.terracottaTintBg, fg: AppColors.terracotta, label: 'Blocked'),
      };

  Future<void> _act(BuildContext context, String action) async {
    final writer = ref.read(recurringWriterProvider);
    // Everything except Edit writes to Firestore — surface a real failure
    // instead of silently no-oping when signed out.
    if (writer == null && action != 'Edit') {
      _notSignedIn(context);
      return;
    }
    try {
      switch (action) {
        case 'Pause':
          await writer?.setState(rule.id, RecurringState.paused);
        case 'Skip next':
          await writer?.skipNext(rule);
        case 'Edit':
          context.push('/recurring/edit', extra: rule);
        case 'Pick new source':
          await _pickNewSource(context, writer);
        case 'End schedule':
          final ok = await showLedgerConfirm(context,
              title: 'End this schedule?',
              body: 'No more entries will be generated. Past entries are kept.',
              confirmLabel: 'End');
          if (ok) await writer?.setState(rule.id, RecurringState.ended);
        case 'Delete':
          if (await confirmDeleteRule(context, rule)) {
            await writer?.delete(rule.id);
          }
        default:
          break;
      }
    } catch (_) {
      if (context.mounted) _failed(context, action);
    }
  }

  static void _failed(BuildContext context, String action) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text("Couldn't ${action.toLowerCase()} — nothing was changed.",
          style: AppType.sans(13, color: AppColors.textOnInk)),
      backgroundColor: AppColors.inkCard,
      behavior: SnackBarBehavior.floating,
    ));
  }

  static void _notSignedIn(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text("Not signed in — changes can't be saved.",
          style: AppType.sans(13, color: AppColors.textOnInk)),
      backgroundColor: AppColors.inkCard,
      behavior: SnackBarBehavior.floating,
    ));
  }

  /// Reassign a blocked rule to a live sub-account and resume it.
  Future<void> _pickNewSource(BuildContext context, dynamic writer) async {
    final r = repo as LedgerRepository;
    final items = [
      for (final a in r.accounts)
        for (final s in r.subsOf(a.id))
          PickerItem(
              id: s.id,
              label: '${a.name} · ${s.name}',
              meta: a.type.label,
              glyph: a.initial,
              tone: a.colorTone),
    ];
    final picked = await showPickerSheet(context,
        title: 'Choose a new source', searchHint: 'Search accounts', items: items);
    if (picked == null) return;
    final sub = r.subById(picked);
    if (sub == null) return;
    final label = '${r.accountById(sub.accountId)?.name ?? ''} · ${sub.name}';
    final ref = AccountRef(accountId: sub.accountId, subAccountId: sub.id, label: label);
    await writer?.reassignSource(rule, ref, '$label → ${rule.kind.label.toLowerCase()}');
  }

  @override
  Widget build(BuildContext context) {
    final t = _tone;
    final chip = _chip;
    final blocked = rule.reviewState == RecurrenceReviewState.blocked;
    final actions = blocked
        ? ['Pick new source', 'End schedule', 'Delete']
        : ['Skip next', 'Pause', 'Edit', 'Delete'];

    return SurfaceCard(
      color: AppColors.surface,
      padding: const EdgeInsets.all(13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          GlyphBadge(glyph: t.glyph, tone: [t.bg.toARGB32(), t.fg.toARGB32()], size: 32, fontSize: 14),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(rule.title, style: AppType.sans(13.5, weight: FontWeight.w600))),
                const SizedBox(width: 6),
                StatusChip(chip.label, bg: chip.bg, fg: chip.fg),
              ]),
              const SizedBox(height: 3),
              Text(_meta(), style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
              if (rule.routeLabel.isNotEmpty)
                Text(rule.routeLabel, style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(MoneyFormatter.magnitude(rule.amount),
                style: AppType.sans(14, weight: FontWeight.w600, numeric: true)),
            const SizedBox(height: 2),
            Text(blocked ? 'Blocked' : _next(),
                style: AppType.sans(10.5, color: AppColors.textTertiary)),
          ]),
        ]),
        if (rule.note != null && rule.note!.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: AppColors.amberTintBg, borderRadius: BorderRadius.circular(9)),
            child: Text(rule.note!, style: AppType.sans(11, height: 1.5, color: AppColors.amberText)),
          ),
        ],
        const SizedBox(height: 11),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            for (final a in actions)
              BusyButton(
                label: a,
                color: a == 'Delete' ? AppColors.terracottaTintBg : AppColors.fill,
                foreground:
                    a == 'Delete' ? AppColors.terracotta : AppColors.neutralFg,
                expand: false,
                height: 30,
                fontSize: 11.5,
                onTap: () => _act(context, a),
              ),
          ],
        ),
      ]),
    );
  }

  String _meta() {
    final mode = rule.mode == RecurringMode.automatic ? 'automatic' : 'review before adding';
    final schedule = switch (rule.interval) {
      RecurringInterval.daily => 'Daily',
      RecurringInterval.weekly => 'Weekly',
      RecurringInterval.yearly => 'Yearly on the ${_ord(rule.anchorDay)}',
      _ => 'Monthly on the ${_ord(rule.anchorDay)}',
    };
    return '$schedule · $mode';
  }

  String _ord(int d) {
    if (d >= 11 && d <= 13) return '${d}th';
    return switch (d % 10) { 1 => '${d}st', 2 => '${d}nd', 3 => '${d}rd', _ => '${d}th' };
  }

  String _next() {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final d = rule.nextOccurrence;
    return '${d.day} ${m[d.month - 1]}';
  }
}

/// Confirms removing the rule itself. Generated entries are real money and are
/// never touched, so the copy says so before the user commits.
Future<bool> confirmDeleteRule(BuildContext context, RecurringRule rule) =>
    showLedgerConfirm(context,
        title: 'Delete this schedule?',
        body:
            'The ${rule.title} schedule is removed for good. Entries it already '
            'added stay in your ledger and balances are untouched.',
        confirmLabel: 'Delete');

class _PausedRow extends StatelessWidget {
  const _PausedRow({required this.rule, required this.ref, this.resumable = true});
  final RecurringRule rule;
  final WidgetRef ref;

  /// Ended schedules use this row too, minus Resume: resuming one would re-seed
  /// the catch-up planner from `lastGeneratedAt` and backfill every entry it
  /// skipped while ended.
  final bool resumable;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: .72,
      child: SurfaceCard(
        radius: 15,
        padding: const EdgeInsets.all(13),
        child: Row(children: [
          GlyphBadge(
              glyph: rule.title.isEmpty ? '•' : rule.title[0],
              tone: const [0xFFEDECE6, 0xFF6B6E66],
              size: 32,
              fontSize: 13),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(rule.title, style: AppType.sans(13, weight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text(rule.note ?? (resumable ? 'Paused' : 'Ended'),
                  style: AppType.sans(11, color: AppColors.textTertiary)),
            ]),
          ),
          if (resumable)
            BusyTextAction(
              label: 'Resume',
              color: AppColors.green,
              onTap: () async {
                final writer = ref.read(recurringWriterProvider);
                if (writer == null) {
                  _RuleCard._notSignedIn(context);
                  return;
                }
                try {
                  await writer.setState(rule.id, RecurringState.enabled);
                } catch (_) {
                  if (context.mounted) _RuleCard._failed(context, 'Resume');
                }
              },
            ),
          const SizedBox(width: 6),
          BusyTextAction(
            label: 'Delete',
            color: AppColors.terracotta,
            onTap: () async {
              final writer = ref.read(recurringWriterProvider);
              if (writer == null) {
                _RuleCard._notSignedIn(context);
                return;
              }
              if (!await confirmDeleteRule(context, rule)) return;
              try {
                await writer.delete(rule.id);
              } catch (_) {
                if (context.mounted) _RuleCard._failed(context, 'Delete');
              }
            },
          ),
        ]),
      ),
    );
  }
}

/// One occurrence awaiting manual approval. Approve creates the transaction
/// (atomically, via [TransactionWriter]) and advances the rule; Dismiss just
/// advances the rule past this occurrence without creating anything.
class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.item, required this.repo, required this.ref});
  final ReviewOccurrence item;
  final LedgerRepository repo;
  final WidgetRef ref;

  RecurringRule get rule => item.rule;

  LedgerTransaction _txn() => LedgerTransaction(
        id: item.transactionId,
        kind: rule.kind,
        title: rule.title,
        amountMinor: rule.amountMinor,
        currency: rule.currency,
        date: item.date,
        source: rule.source,
        destination: rule.destination,
        tagId: rule.tagId,
        recurringRuleId: rule.id,
        creationSource: CreationSource.recurring,
      );

  Future<void> _advance() async {
    await ref.read(recurringWriterProvider)?.markGenerated(
          rule.id,
          lastGeneratedAt: item.date,
          nextOccurrence: nextOccurrence(item.date, rule.interval, rule.anchorDay),
        );
  }

  Future<void> _approve(BuildContext context) async {
    final writer = ref.read(transactionWriterProvider);
    if (writer == null) {
      _snack(context, "Not signed in — can't add yet.");
      return;
    }
    try {
      await writer.create(_txn());
      await _advance();
      if (context.mounted) _snack(context, 'Added ${rule.title}');
    } catch (_) {
      if (context.mounted) _snack(context, "Couldn't add — check the schedule's account.");
    }
  }

  Future<void> _dismiss(BuildContext context) async {
    if (ref.read(recurringWriterProvider) == null) {
      _snack(context, "Not signed in — can't skip yet.");
      return;
    }
    try {
      await _advance();
      if (context.mounted) _snack(context, 'Skipped ${rule.title}');
    } catch (_) {
      if (context.mounted) _snack(context, "Couldn't skip — try again.");
    }
  }

  void _snack(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: AppType.sans(13, color: AppColors.textOnInk)),
      backgroundColor: AppColors.inkCard,
      behavior: SnackBarBehavior.floating,
    ));
  }

  static String _d(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${m[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      color: AppColors.amberTintBg,
      padding: const EdgeInsets.all(13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          GlyphBadge(
              glyph: rule.kind.glyph,
              tone: const [0xFFFBF3E2, 0xFF8A5A12],
              size: 32,
              fontSize: 14),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(rule.title, style: AppType.sans(13.5, weight: FontWeight.w600))),
                const SizedBox(width: 6),
                StatusChip('Review', bg: AppColors.amberTintBg, fg: AppColors.amber),
              ]),
              const SizedBox(height: 3),
              Text('Due ${_d(item.date)} · awaiting your approval',
                  style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
              if (rule.routeLabel.isNotEmpty)
                Text(rule.routeLabel,
                    style: AppType.sans(11, height: 1.4, color: AppColors.textTertiary)),
            ]),
          ),
          Text(MoneyFormatter.magnitude(rule.amount),
              style: AppType.sans(14, weight: FontWeight.w600, numeric: true)),
        ]),
        const SizedBox(height: 11),
        Row(children: [
          Expanded(
            child: BusyButton(
              label: 'Approve & add',
              color: AppColors.green,
              foreground: const Color(0xFFEAF3EC),
              height: 34,
              fontSize: 12.5,
              onTap: () => _approve(context),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: BusyButton(
              label: 'Skip this one',
              outline: true,
              height: 34,
              fontSize: 12.5,
              onTap: () => _dismiss(context),
            ),
          ),
        ]),
      ]),
    );
  }
}

class _AttentionBanner extends StatelessWidget {
  const _AttentionBanner({required this.rules});
  final List<RecurringRule> rules;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.terracottaTintBg,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: AppColors.terracotta.withValues(alpha: .22)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.error_outline, size: 17, color: AppColors.terracotta),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Attention needed · ${rules.length} schedule${rules.length == 1 ? '' : 's'}',
                style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.terracottaText)),
            const SizedBox(height: 4),
            for (final r in rules)
              Text('${r.title} — ${r.note ?? 'needs review'}',
                  style: AppType.sans(11.5, height: 1.5, color: const Color(0xFF96574A))),
          ]),
        ),
      ]),
    );
  }
}

/// User-facing safety net for schedules that could not generate this run.
class _CatchupProblemBanner extends StatelessWidget {
  const _CatchupProblemBanner({required this.problems, required this.rules});
  final List<({String ruleId, SkipReason reason})> problems;
  final List<RecurringRule> rules;

  String _title(String ruleId) =>
      rules.where((r) => r.id == ruleId).map((r) => r.title).firstOrNull ??
      'Schedule';

  String _message(SkipReason reason) => switch (reason) {
        SkipReason.blockedAccount =>
          'account unavailable — check the linked account',
        SkipReason.error =>
          "couldn't generate — will retry on next open",
        _ => '',
      };

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.terracottaTintBg,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: AppColors.terracotta.withValues(alpha: .45)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.error_outline,
              size: 17, color: AppColors.terracotta),
          const SizedBox(width: 8),
          Text("Couldn't generate · ${problems.length}",
              style: AppType.sans(12.5, weight: FontWeight.w600, color: AppColors.terracottaText)),
        ]),
        const SizedBox(height: 8),
        for (final problem in problems) ...[
          Text('${_title(problem.ruleId)} — ${_message(problem.reason)}',
              style: AppType.sans(11, height: 1.4, color: const Color(0xFF96574A))),
          const SizedBox(height: 6),
        ],
      ]),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();
  @override
  Widget build(BuildContext context) => SurfaceCard(
        padding: const EdgeInsets.all(22),
        child: Column(children: [
          Text('No recurring schedules', style: AppType.sans(14, weight: FontWeight.w600)),
          const SizedBox(height: 5),
          Text('Add rent, salary, SIPs or subscriptions to see them here.',
              textAlign: TextAlign.center,
              style: AppType.sans(11.5, height: 1.5, color: AppColors.textTertiary)),
        ]),
      );
}
