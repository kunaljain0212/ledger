import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/insights.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/txn_filters.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/money_text.dart';
import '../../widgets/transaction_row.dart';
import '../../widgets/txn_filter_sheet.dart';
import '../transactions/transactions_screen.dart';
import 'chart_tooltip.dart';

/// Statistics — explains where money went and whether net worth is growing,
/// derived entirely from the canonical transactions + balances (no hardcoded
/// figures). Analytics exclude transfers and corrections; every chart has a
/// text summary so colour is never the only signal.
class StatisticsScreen extends ConsumerWidget {
  const StatisticsScreen({
    super.key,
    this.onOpenActivity,
    this.onOpenCreditCards,
  });

  final ValueChanged<ActivityViewRequest>? onOpenActivity;
  final VoidCallback? onOpenCreditCards;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final stats = ref.watch(insightsStatsProvider);
    final filter = ref.watch(insightsFilterProvider);
    // The flow figures come from a callable, so a filter change leaves the old
    // numbers on screen until it answers. Shimmer them instead: a figure that
    // silently belongs to the previous filter is worse than no figure.
    final loading = ref.watch(insightsPayloadProvider).isLoading;
    final hidden = ref.watch(hiddenBalanceProvider);
    final splits = ref.watch(splitRowInfoProvider);

    if (!repo.loaded) return const _Loading();

    final maxTag = stats.tagSpends.isEmpty
        ? 1
        : stats.tagSpends.map((t) => t.minor).reduce((a, b) => a > b ? a : b);

    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 116),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Statistics', style: AppType.screenTitle),
              const SizedBox(height: 13),
              // The same filters Activity uses, so a window like "the Axis card
              // since the 15th" is expressible here too — the fixed period
              // chips could only ever offer whole calendar months.
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    FiltersChip(
                      // The window is already spelled out by the preset chips
                      // beside it (and there is always one), so counting it here
                      // would leave the chip permanently lit with a clear that
                      // appears to do nothing.
                      count: filter.activeCount -
                          (filter.range != null ? 1 : 0),
                      onTap: () async {
                        final result = await showTxnFilterSheet(
                          context,
                          initial: filter,
                          repo: repo,
                          fields: const {
                            FilterField.dateRange,
                            FilterField.account,
                            FilterField.tag,
                          },
                        );
                        if (result != null) {
                          ref.read(insightsFilterProvider.notifier).set(result);
                        }
                      },
                      onClear: () =>
                          ref.read(insightsFilterProvider.notifier).reset(),
                    ),
                    const SizedBox(width: 7),
                    for (final p in const [
                      RangePreset.thisMonth,
                      RangePreset.lastMonth,
                      RangePreset.threeMonths,
                      RangePreset.sixMonths,
                      RangePreset.thisYear,
                    ]) ...[
                      LedgerChip(p.label,
                          selected: RangePreset.of(filter.range) == p,
                          onTap: () => ref
                              .read(insightsFilterProvider.notifier)
                              .set(filter.copyWith(range: () => p.range()))),
                      const SizedBox(width: 7),
                    ],
                  ],
                ),
              ),
              if (filter.narrowsBeyondDates) ...[
                const SizedBox(height: 9),
                Text(filterSummary(filter, repo),
                    style: AppType.sans(11.5,
                        height: 1.4, color: AppColors.textTertiary)),
              ],
            ]),
          ),
          // Net worth is a position, not a sum over the filtered rows, so an
          // account or tag filter would leave it answering a different question
          // than the one on screen. Hidden rather than quietly wrong.
          if (!filter.narrowsBeyondDates) ...[
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: _NetWorthHero(stats: stats, hidden: hidden),
            ),
          ],
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Row(children: [
              Expanded(
                  child: _MiniCard(
                      label: 'SAVINGS RATE',
                      value: '${stats.savingsRatePct}%',
                      sub: stats.rangeLabel.toLowerCase(),
                      loading: loading)),
              const SizedBox(width: 9),
              Expanded(
                  child: _MiniCard(
                      label: 'AVG DAILY SPEND',
                      value: hidden
                          ? MoneyFormatter.hiddenMask
                          : MoneyFormatter.magnitude(Money(stats.avgDailyMinor)),
                      sub: '${stats.daysRecorded} days',
                      loading: loading)),
            ]),
          ),
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SectionHeader('Spending by tag',
                  trailing: loading
                      ? null
                      : '${hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(Money(stats.spendTotalMinor))} total'),
              if (loading)
                const _ShimmerBars()
              else if (stats.tagSpends.isEmpty)
                const _EmptyNote('No spending recorded in this period yet.')
              else
                _TagSpendCard(
                    tags: stats.tagSpends,
                    total: stats.spendTotalMinor,
                    maxVal: maxTag,
                    hidden: hidden,
                    onOpenActivity: onOpenActivity,
                    filter: filter),
              const SizedBox(height: 9),
              Text(
                'Percentage changes compare with the equally long period before this one. Transfers and balance corrections are excluded. Card purchases count on the purchase date; card payments are transfers and are not counted again.',
                style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
              ),
            ]),
          ),
          if (stats.upcoming.isNotEmpty) ...[
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: _StillToCome(stats: stats, hidden: hidden),
            ),
          ],
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SectionHeader('Income vs spending',
                  trailing: loading ? null : stats.rangeLabel),
              SurfaceCard(
                padding: const EdgeInsets.all(15),
                child: loading
                    ? const _ShimmerChart()
                    : _IncomeVsSpending(months: stats.buckets, hidden: hidden),
              ),
            ]),
          ),
          if (loading) ...[
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    SectionHeader('Largest expenses'),
                    SurfaceCard(
                        clip: true,
                        padding: EdgeInsets.zero,
                        child: ShimmerRows(rows: 3)),
                  ]),
            ),
          ] else if (stats.largest.isNotEmpty) ...[
            const SizedBox(height: 22),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SectionHeader('Largest expenses'),
                SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    for (final (i, t) in stats.largest.indexed)
                      InkWell(
                        onTap: () => context.push('/txn/${t.id}'),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: i < stats.largest.length - 1
                              ? const BoxDecoration(
                                  border: Border(bottom: BorderSide(color: AppColors.hairline)))
                              : null,
                          child: Row(children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(t.title, style: AppType.sans(13, weight: FontWeight.w500)),
                              const SizedBox(height: 2),
                              // Same meta contract as every transaction list:
                              // built inline, a participant's split row (which
                              // moved no account) ended in a dangling "· ".
                              Text(
                                  transactionMeta(
                                      t, repo.tagById(t.tagId)?.name,
                                      split: splits[t.sharedExpenseId]),
                                  style: AppType.rowMeta),
                            ]),
                          ),
                          // Shared payer rows move the full amount in cash, but
                          // every Insights figure (including this ranking) is
                          // about this user's own share.
                          MoneyText(
                              Money(t.analyticsMinor, currency: t.currency),
                              key: Key('largestExpenseAmount_${t.id}'),
                              sign: SignMode.none, hidden: hidden, style: AppType.amount),
                          ]),
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
          ],
          if (!filter.narrowsBeyondDates) ...[
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SectionHeader('Credit cards'),
              InkWell(
                onTap: onOpenCreditCards,
                borderRadius: BorderRadius.circular(Radii.card),
                child: SurfaceCard(
                  padding: const EdgeInsets.all(15),
                  child: Column(children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('Total utilisation',
                        style: AppType.sans(12.5, color: AppColors.textSecondary)),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '${stats.cardUtilPct}% of ${MoneyFormatter.magnitude(Money(stats.cardLimitMinor))}',
                        textAlign: TextAlign.right,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.sans(13, weight: FontWeight.w600, numeric: true),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 9),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: (stats.cardUtilPct / 100).clamp(0, 1),
                      minHeight: 8,
                      backgroundColor: AppColors.fill,
                      color: AppColors.amber,
                    ),
                  ),
                  ]),
                ),
              ),
            ]),
          ),
          ],
          if (!stats.exact) ...[
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Text(
                  'This window is bigger than the database will count in one '
                  'pass, so these figures are a floor — narrow the range for '
                  'exact numbers.',
                  style: AppType.sans(11,
                      height: 1.5, color: AppColors.textTertiary)),
            ),
          ],
        ],
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();
  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator(color: AppColors.green));
}

class _EmptyNote extends StatelessWidget {
  const _EmptyNote(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => SurfaceCard(
        padding: const EdgeInsets.all(18),
        child: Center(child: Text(text, style: AppType.sans(12.5, color: AppColors.textTertiary))),
      );
}

/// Formats the change between two consecutive chart values as a compact
/// "+12% vs Jun" string (percent when the base allows it, absolute delta
/// otherwise; absolute deltas are suppressed while balances are hidden).
String? _deltaVs(int cur, int prev, String vsLabel, {required bool hidden}) {
  final diff = cur - prev;
  if (diff == 0) return 'No change vs $vsLabel';
  final sign = diff > 0 ? '+' : '−';
  if (prev != 0) {
    final pct = diff.abs() / prev.abs() * 100;
    final s = pct >= 10 ? pct.round().toString() : pct.toStringAsFixed(1);
    return '$sign$s% vs $vsLabel';
  }
  if (hidden) return null; // Don't leak an absolute amount through the delta.
  return '$sign${MoneyFormatter.magnitude(Money(diff))} vs $vsLabel';
}

class _NetWorthHero extends StatefulWidget {
  const _NetWorthHero({required this.stats, required this.hidden});
  final Statistics stats;
  final bool hidden;

  @override
  State<_NetWorthHero> createState() => _NetWorthHeroState();
}

class _NetWorthHeroState extends State<_NetWorthHero> {
  /// Selected month index on the sparkline; null → no guide/tooltip shown.
  int? _sel;

  @override
  Widget build(BuildContext context) {
    final stats = widget.stats;
    final hidden = widget.hidden;
    // Build a net-worth series from the trailing months' cash flow, anchored to
    // the current net worth (an honest approximation until balance-update
    // history is recorded per ADR-0002).
    final nw = stats.summary.netWorth.minorUnits;
    final series = <int>[];
    var running = nw;
    for (final m in stats.months.reversed) {
      series.insert(0, running);
      running -= (m.incomeMinor - m.spendingMinor);
    }
    final maxV = series.isEmpty ? 1 : series.reduce((a, b) => a > b ? a : b);
    final minV = series.isEmpty ? 0 : series.reduce((a, b) => a < b ? a : b);

    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(color: AppColors.inkCard, borderRadius: BorderRadius.circular(18)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('NET WORTH · ${stats.rangeLabel.toUpperCase()}',
            style: AppType.sans(10.5,
                weight: FontWeight.w500,
                color: AppColors.textOnInk.withValues(alpha: .55),
                letterSpacing: .6)),
        const SizedBox(height: 6),
        MoneyText(stats.summary.netWorth,
            serif: true, serifSize: 34, color: AppColors.textOnInk, hidden: hidden, semanticPrefix: 'Net worth'),
        const SizedBox(height: 5),
        Text(
            hidden
                ? 'Assets ${MoneyFormatter.hiddenMask} · card debt ${MoneyFormatter.hiddenMask}'
                : 'Assets ${MoneyFormatter.magnitude(stats.summary.assets)} · card debt ${MoneyFormatter.magnitude(stats.summary.liabilities)}',
            style: AppType.sans(11.5, color: AppColors.textOnInk.withValues(alpha: .5))),
        const SizedBox(height: 16),
        LayoutBuilder(builder: (context, box) {
          const chartH = 96.0;
          final w = box.maxWidth;
          final n = series.length;
          final sel = (_sel != null && _sel! < n) ? _sel : null;
          final range = (maxV - minV) == 0 ? 1 : (maxV - minV);
          int idxAt(double dx) =>
              n < 2 ? 0 : (dx / w * (n - 1)).round().clamp(0, n - 1);
          Offset pointFor(int i) => Offset(
              n < 2 ? w / 2 : w * i / (n - 1),
              chartH * (1 - (series[i] - minV) / range) * 0.9 + chartH * 0.05);
          return Semantics(
            label:
                'Net worth chart. Tap or drag to inspect a month.',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (n == 0) return;
                final i = idxAt(d.localPosition.dx);
                setState(() => _sel = _sel == i ? null : i);
              },
              onHorizontalDragStart: (d) {
                if (n == 0) return;
                setState(() => _sel = idxAt(d.localPosition.dx));
              },
              onHorizontalDragUpdate: (d) {
                if (n == 0) return;
                setState(() => _sel = idxAt(d.localPosition.dx));
              },
              child: SizedBox(
                key: const Key('statsNetWorthChart'),
                height: chartH,
                width: double.infinity,
                child: Stack(children: [
                  Positioned.fill(
                    child: CustomPaint(
                        painter:
                            _SparklinePainter(series, maxV, minV, selected: sel)),
                  ),
                  if (sel != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomSingleChildLayout(
                          delegate: ChartTooltipLayout(pointFor(sel)),
                          child: _netWorthTooltip(series, sel),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
          );
        }),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final m in stats.months)
              Text(m.label, style: AppType.sans(10, color: AppColors.textOnInk.withValues(alpha: .4))),
          ],
        ),
      ]),
    );
  }

  /// The bubble shown over the sparkline: month, net worth, change vs prev.
  Widget _netWorthTooltip(List<int> series, int i) {
    final label = i < widget.stats.months.length ? widget.stats.months[i].label : '';
    final value = widget.hidden
        ? MoneyFormatter.hiddenMask
        : MoneyFormatter.signed(Money(series[i]));
    final delta = i > 0
        ? _deltaVs(series[i], series[i - 1], widget.stats.months[i - 1].label,
            hidden: widget.hidden)
        : null;
    return ChartTooltipBubble(
      key: const Key('netWorthTooltip'),
      // Light surface bubble on the dark ink hero.
      onInk: true,
      semanticsLabel:
          'Net worth in $label: $value${delta != null ? '. $delta' : ''}',
      children: [
        Text(label.toUpperCase(),
            style: AppType.sans(9.5,
                weight: FontWeight.w600,
                color: AppColors.textTertiary,
                letterSpacing: .8)),
        const SizedBox(height: 2),
        Text(value, style: AppType.serif(19, color: AppColors.textPrimary)),
        if (delta != null) ...[
          const SizedBox(height: 2),
          Text(delta,
              style: AppType.sans(10.5,
                  color: AppColors.textSecondary, numeric: true)),
        ],
      ],
    );
  }
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter(this.series, this.maxV, this.minV, {this.selected});
  final List<int> series;
  final int maxV;
  final int minV;
  final int? selected;

  @override
  void paint(Canvas canvas, Size size) {
    if (series.length < 2) return;
    final range = (maxV - minV) == 0 ? 1 : (maxV - minV);
    final path = Path();
    final fill = Path();
    for (var i = 0; i < series.length; i++) {
      final x = size.width * i / (series.length - 1);
      final y = size.height * (1 - (series[i] - minV) / range) * 0.9 + size.height * 0.05;
      if (i == 0) {
        path.moveTo(x, y);
        fill.moveTo(x, y);
      } else {
        path.lineTo(x, y);
        fill.lineTo(x, y);
      }
    }
    fill
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = AppColors.greenSoft.withValues(alpha: .13));
    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.greenSoft
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round,
    );

    // Selection guide: vertical hairline through the month + a marker dot.
    final sel = selected;
    if (sel != null && sel >= 0 && sel < series.length) {
      final x = size.width * sel / (series.length - 1);
      final y = size.height * (1 - (series[sel] - minV) / range) * 0.9 +
          size.height * 0.05;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = AppColors.textOnInk.withValues(alpha: .35)
          ..strokeWidth = 1,
      );
      canvas.drawCircle(Offset(x, y), 5.5,
          Paint()..color = AppColors.textOnInk.withValues(alpha: .9));
      canvas.drawCircle(Offset(x, y), 3.5, Paint()..color = AppColors.green);
    }
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter old) =>
      old.series != series || old.selected != selected;
}

class _IncomeVsSpending extends StatefulWidget {
  const _IncomeVsSpending({required this.months, required this.hidden});
  final List<MonthFlow> months;
  final bool hidden;

  @override
  State<_IncomeVsSpending> createState() => _IncomeVsSpendingState();
}

class _IncomeVsSpendingState extends State<_IncomeVsSpending> {
  /// Selected month index; null → no bar highlighted, no tooltip.
  int? _sel;

  @override
  Widget build(BuildContext context) {
    final months = widget.months;
    final maxV = months.fold<int>(1, (m, f) {
      final hi = f.incomeMinor > f.spendingMinor ? f.incomeMinor : f.spendingMinor;
      return hi > m ? hi : m;
    });
    final sel = (_sel != null && _sel! < months.length) ? _sel : null;
    return Column(children: [
      LayoutBuilder(builder: (context, box) {
        final n = months.length;
        return SizedBox(
          height: 120,
          child: Stack(children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (i, m) in months.indexed)
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: 'Show details for ${m.label}',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _sel = _sel == i ? null : i),
                        child: Container(
                          key: Key('statsMonthBar$i'),
                          decoration: BoxDecoration(
                            color: sel == i ? AppColors.fill : null,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                SizedBox(
                                  height: 100,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      _bar(m.incomeMinor / maxV, AppColors.green,
                                          dimmed: sel != null && sel != i),
                                      const SizedBox(width: 3),
                                      _bar(m.spendingMinor / maxV,
                                          AppColors.terracottaSoft,
                                          dimmed: sel != null && sel != i),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(m.label,
                                    style: AppType.sans(10,
                                        weight: sel == i
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: sel == i
                                            ? AppColors.textPrimary
                                            : AppColors.textTertiary)),
                              ]),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (sel != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomSingleChildLayout(
                    delegate: ChartTooltipLayout(Offset(
                        box.maxWidth * (sel + 0.5) / n,
                        _barTopY(months[sel], maxV))),
                    child: _monthTooltip(sel),
                  ),
                ),
              ),
          ]),
        );
      }),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.only(top: 12),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.hairline))),
        child: Row(children: [
          _legend(AppColors.green, 'Income'),
          const SizedBox(width: 14),
          _legend(AppColors.terracottaSoft, 'Spending'),
        ]),
      ),
    ]);
  }

  /// Y of the taller bar's top edge within the 100px bar area — the tooltip
  /// anchor for a month column.
  double _barTopY(MonthFlow m, int maxV) {
    final hi = m.incomeMinor > m.spendingMinor ? m.incomeMinor : m.spendingMinor;
    return (100 - (hi / maxV).clamp(0, 1) * 100).toDouble();
  }

  /// The bubble for a selected month: income, spending, net, change vs prev.
  Widget _monthTooltip(int i) {
    final months = widget.months;
    final hidden = widget.hidden;
    final m = months[i];
    String fmt(int minor) =>
        hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(Money(minor));
    final income = fmt(m.incomeMinor);
    final spending = fmt(m.spendingMinor);
    final net = hidden
        ? MoneyFormatter.hiddenMask
        : MoneyFormatter.withFlowSign(Money(m.incomeMinor - m.spendingMinor));
    final delta = i > 0
        ? _deltaVs(m.spendingMinor, months[i - 1].spendingMinor,
            months[i - 1].label, hidden: hidden)
        : null;
    Widget row(Color dot, String label, String value) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                    color: dot, borderRadius: BorderRadius.circular(2.5))),
            const SizedBox(width: 5),
            Text('$label ',
                style: AppType.sans(10.5,
                    color: AppColors.textOnInk.withValues(alpha: .65))),
            Text(value,
                style: AppType.sans(11,
                    weight: FontWeight.w600,
                    color: AppColors.textOnInk,
                    numeric: true)),
          ],
        );
    return ChartTooltipBubble(
      key: const Key('monthFlowTooltip'),
      // Ink bubble on the light surface card.
      onInk: false,
      semanticsLabel:
          '${m.label}: income $income, spending $spending, net $net'
          '${delta != null ? '. Spending $delta' : ''}',
      children: [
        Text(m.label.toUpperCase(),
            style: AppType.sans(9.5,
                weight: FontWeight.w600,
                color: AppColors.textOnInk.withValues(alpha: .55),
                letterSpacing: .8)),
        const SizedBox(height: 4),
        row(AppColors.greenOnInk, 'Income', income),
        const SizedBox(height: 3),
        row(AppColors.terracottaOnInk, 'Spending', spending),
        const SizedBox(height: 4),
        Text('Net $net',
            style: AppType.serif(16, color: AppColors.textOnInk)),
        if (delta != null) ...[
          const SizedBox(height: 2),
          Text('Spending $delta',
              style: AppType.sans(10,
                  color: AppColors.textOnInk.withValues(alpha: .6),
                  numeric: true)),
        ],
      ],
    );
  }

  Widget _bar(double frac, Color color, {bool dimmed = false}) => Container(
        width: 9,
        height: (frac.clamp(0, 1) * 100).toDouble(),
        decoration: BoxDecoration(
            color: dimmed ? color.withValues(alpha: .35) : color,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
      );

  Widget _legend(Color c, String label) => Row(children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 5),
        Text(label, style: AppType.sans(11, color: AppColors.textSecondary)),
      ]);
}

class _MiniCard extends StatelessWidget {
  const _MiniCard(
      {required this.label,
      required this.value,
      required this.sub,
      this.loading = false});
  final String label;
  final String value;
  final String sub;

  /// Shimmer the figure, keep the label: the card's identity doesn't change
  /// while its number is being fetched, so only the number should move.
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 15,
      padding: const EdgeInsets.all(13),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: AppType.sans(10.5,
                weight: FontWeight.w500, color: AppColors.textTertiary, letterSpacing: .5)),
        const SizedBox(height: 5),
        if (loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 4),
            child: ShimmerBox(width: 64, height: 19),
          )
        else
          Text(value,
              style: AppType.sans(19, weight: FontWeight.w600, numeric: true)),
        const SizedBox(height: 2),
        if (loading)
          const ShimmerBox(width: 46, height: 9)
        else
          Text(sub, style: AppType.sans(10.5, color: AppColors.textTertiary)),
      ]),
    );
  }
}

/// Stand-in for the ranked tag bars while their figures are in flight.
class _ShimmerBars extends StatelessWidget {
  const _ShimmerBars();

  /// As many rows as the real card shows before its "Other" fold.
  static const bars = Statistics.topTagCount;

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(children: [
        for (var i = 0; i < bars; i++) ...[
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Expanded(child: ShimmerBox(width: 90, height: 11)),
              const SizedBox(width: 8),
              const ShimmerBox(width: 54, height: 11),
            ]),
            const SizedBox(height: 7),
            // The bars shorten down the ranking, so the placeholder reads as a
            // ranking rather than as a block of identical rows.
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: 1 - i * 0.15,
              child: const ShimmerBox(width: double.infinity, height: 8),
            ),
          ]),
          if (i != bars - 1) const SizedBox(height: 13),
        ],
      ]),
    );
  }
}

/// Stand-in for the income-vs-spending bars, same height as the real chart so
/// the page doesn't jump when the figures land.
class _ShimmerChart extends StatelessWidget {
  const _ShimmerChart();

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      SizedBox(
        height: 120,
        child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < 6; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          ShimmerBox(
                              width: double.infinity,
                              height: 40 + (i.isEven ? 34 : 12),
                              radius: 4),
                          const SizedBox(height: 6),
                          const ShimmerBox(width: 22, height: 8),
                        ]),
                  ),
                ),
            ]),
      ),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.only(top: 12),
        decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: AppColors.hairline))),
        child: Row(children: const [
          ShimmerBox(width: 60, height: 9),
          SizedBox(width: 14),
          ShimmerBox(width: 66, height: 9),
        ]),
      ),
    ]);
  }
}

/// The spending-by-tag card. Shows the top [Statistics.topTagCount] tags and
/// folds the tail into an "Other" row that expands into the exact per-tag
/// breakdown — as the tail grows it stays inspectable instead of opaque.
class _TagSpendCard extends StatefulWidget {
  const _TagSpendCard({
    required this.tags,
    required this.total,
    required this.maxVal,
    required this.hidden,
    required this.onOpenActivity,
    required this.filter,
  });

  final List<TagSpend> tags;
  final int total;
  final int maxVal;
  final bool hidden;
  final ValueChanged<ActivityViewRequest>? onOpenActivity;

  /// Passed to Activity with the tag, so the rows it opens on are the ones this
  /// bar was drawn from — the same window and the same account.
  final TxnFilters filter;

  @override
  State<_TagSpendCard> createState() => _TagSpendCardState();
}

class _TagSpendCardState extends State<_TagSpendCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tags = widget.tags;
    final rest = tags.skip(Statistics.topTagCount).toList();
    final shown = _expanded ? tags : tags.take(Statistics.topTagCount).toList();

    Widget bar(TagSpend b) => _TagBar(
        label: b.label,
        amount: b.minor,
        prevAmount: b.prevMinor,
        total: widget.total,
        maxVal: widget.maxVal,
        hidden: widget.hidden,
        color: Color(b.colorArgb),
        onTap: () => widget.onOpenActivity?.call(ActivityViewRequest(
            tagIds: b.tagIds,
            tagLabel: b.label,
            range: widget.filter.range,
            accountId: widget.filter.accountId)));

    return SurfaceCard(
      padding: const EdgeInsets.all(15),
      child: Column(children: [
        for (final b in shown) ...[
          bar(b),
          if (b != shown.last || rest.isNotEmpty) const SizedBox(height: 13),
        ],
        if (rest.isEmpty)
          const SizedBox.shrink()
        else if (_expanded)
          Semantics(
            button: true,
            label: 'Show less',
            child: InkWell(
              key: const Key('statsTagCollapse'),
              onTap: () => setState(() => _expanded = false),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Text('Show less',
                      style: AppType.sans(12.5,
                          weight: FontWeight.w500, color: AppColors.textSecondary)),
                  const SizedBox(width: 2),
                  const Icon(Icons.keyboard_arrow_up_rounded,
                      size: 18, color: AppColors.textTertiary),
                ]),
              ),
            ),
          )
        else
          Semantics(
            button: true,
            label: 'Other, ${rest.length} tags. Show the per-tag breakdown.',
            // The bar itself carries the amount; the label adds the action.
            child: _TagBar(
              key: const Key('statsTagExpand'),
              label: 'Other · ${rest.length} ${rest.length == 1 ? 'tag' : 'tags'}',
              amount: rest.fold(0, (s, t) => s + t.minor),
              total: widget.total,
              maxVal: widget.maxVal,
              hidden: widget.hidden,
              color: const Color(Statistics.otherColorArgb),
              chevron: Icons.keyboard_arrow_down_rounded,
              onTap: () => setState(() => _expanded = true),
            ),
          ),
      ]),
    );
  }
}

const _monthAbbr = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Recurring expenses already committed for the rest of the window — spending
/// that will land whether or not anything else is bought. Amounts are this
/// user's share; a rule split with a friend counts its share only.
class _StillToCome extends StatelessWidget {
  const _StillToCome({required this.stats, required this.hidden});
  final Statistics stats;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final upcoming = stats.upcoming;
    final shown = upcoming.take(3).toList();
    final total = stats.upcomingTotalMinor;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionHeader('Still to come',
          trailing: hidden
              ? MoneyFormatter.hiddenMask
              : MoneyFormatter.magnitude(Money(total))),
      SurfaceCard(
        clip: true,
        padding: EdgeInsets.zero,
        child: Column(children: [
          for (final (i, u) in shown.indexed)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: i < shown.length - 1
                  ? const BoxDecoration(
                      border: Border(bottom: BorderSide(color: AppColors.hairline)))
                  : null,
              child: Row(children: [
                SizedBox(
                  width: 52,
                  child: Text('${u.date.day} ${_monthAbbr[u.date.month - 1]}',
                      style: AppType.sans(11.5,
                          weight: FontWeight.w500,
                          color: AppColors.textTertiary,
                          numeric: true)),
                ),
                Expanded(
                  child: Text(u.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.sans(13, weight: FontWeight.w500)),
                ),
                MoneyText(Money(u.minor),
                    sign: SignMode.none, hidden: hidden, style: AppType.amount),
              ]),
            ),
          InkWell(
            key: const Key('statsUpcomingAll'),
            onTap: () => context.push('/recurring'),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: AppColors.hairline))),
              child: Text(
                  upcoming.length > shown.length
                      ? '${upcoming.length - shown.length} more · view all recurring'
                      : 'View all recurring',
                  style: AppType.sans(12,
                      weight: FontWeight.w500, color: AppColors.textSecondary)),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 9),
      Text(
        'Recurring expenses due before this period ends that are not in the ledger yet — a date already past means the entry has not been generated yet. Shared rules count your share.',
        style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
      ),
    ]);
  }
}

/// A tag's change against the previous period: `+40%` / `−12%`, or `new` when
/// the tag had no spend to compare against. The sign carries the meaning, so
/// colour is never the only signal.
class _DeltaChip extends StatelessWidget {
  const _DeltaChip(this.amount, this.prevAmount);
  final int amount;
  final int prevAmount;

  @override
  Widget build(BuildContext context) {
    if (prevAmount <= 0) {
      return _label('new', AppColors.textTertiary, 'new this period');
    }
    final pct = ((amount - prevAmount) / prevAmount * 100).round();
    if (pct == 0) return const SizedBox.shrink();
    final up = pct > 0;
    return _label(
      '${up ? '+' : '−'}${pct.abs()}%',
      up ? AppColors.terracottaText : AppColors.green,
      '${up ? 'up' : 'down'} ${pct.abs()} percent versus the previous period',
    );
  }

  Widget _label(String text, Color color, String semantics) => Padding(
        padding: const EdgeInsets.only(left: 5),
        child: Semantics(
          label: semantics,
          excludeSemantics: true,
          child: Text(text,
              style: AppType.sans(11,
                  weight: FontWeight.w600, color: color, numeric: true)),
        ),
      );
}

class _TagBar extends StatelessWidget {
  const _TagBar(
      {super.key,
      required this.label,
      required this.amount,
      required this.total,
      required this.maxVal,
      required this.hidden,
      required this.color,
      this.prevAmount,
      this.chevron,
      this.onTap});
  final String label;
  final int amount;

  /// The same tag in the previous period, for the change chip. Null on the
  /// synthesized Other row — an aggregate-vs-aggregate change is noise.
  final int? prevAmount;
  final int total;
  final int maxVal;
  final bool hidden;
  final Color color;
  final IconData? chevron;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pct = total == 0 ? 0 : (amount / total * 100).round();
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.sans(12.5, weight: FontWeight.w500)),
                ),
                if (prevAmount != null) _DeltaChip(amount, prevAmount!),
              ],
            ),
          ),
          MoneyText(Money(amount),
              sign: SignMode.none,
              hidden: hidden,
              style: AppType.sans(12.5, weight: FontWeight.w500, numeric: true)),
          const SizedBox(width: 4),
          Text('· $pct%', style: AppType.sans(12.5, color: AppColors.textTertiary, numeric: true)),
          if (chevron != null)
            Icon(chevron, size: 18, color: AppColors.textTertiary),
        ],
      ),
      const SizedBox(height: 5),
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: LinearProgressIndicator(
          value: maxVal == 0 ? 0 : (amount / maxVal).clamp(0, 1),
          minHeight: 8,
          backgroundColor: AppColors.fill,
          color: color,
        ),
      ),
      ]),
    );
  }
}
