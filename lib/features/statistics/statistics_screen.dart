import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../widgets/common.dart';
import '../../widgets/money_text.dart';

/// Statistics — explains where money went and whether net worth is growing,
/// derived entirely from the canonical transactions + balances (no hardcoded
/// figures). Analytics exclude transfers and corrections; every chart has a
/// text summary so colour is never the only signal.
class StatisticsScreen extends ConsumerWidget {
  const StatisticsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final stats = ref.watch(statisticsProvider);
    final period = ref.watch(statsPeriodProvider);
    final hidden = ref.watch(hiddenBalanceProvider);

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
              SizedBox(
                height: 32,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: StatsPeriod.values.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 7),
                  itemBuilder: (_, i) {
                    final p = StatsPeriod.values[i];
                    return LedgerChip(p.label,
                        selected: period == p,
                        onTap: () => ref.read(statsPeriodProvider.notifier).set(p));
                  },
                ),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: _NetWorthHero(stats: stats, hidden: hidden),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Row(children: [
              Expanded(
                  child: _MiniCard(
                      label: 'SAVINGS RATE',
                      value: '${stats.summary.savingsRatePct}%',
                      sub: period.label.toLowerCase())),
              const SizedBox(width: 9),
              Expanded(
                  child: _MiniCard(
                      label: 'AVG DAILY SPEND',
                      value: hidden
                          ? MoneyFormatter.hiddenMask
                          : MoneyFormatter.magnitude(Money(stats.avgDailyMinor)),
                      sub: '${stats.daysRecorded} days recorded')),
            ]),
          ),
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SectionHeader('Spending by tag',
                  trailing:
                      '${hidden ? MoneyFormatter.hiddenMask : MoneyFormatter.magnitude(Money(stats.spendTotalMinor))} total'),
              if (stats.tagSpends.isEmpty)
                const _EmptyNote('No spending recorded this month yet.')
              else
                SurfaceCard(
                  padding: const EdgeInsets.all(15),
                  child: Column(children: [
                    for (final b in stats.tagSpends) ...[
                      _TagBar(
                          label: b.label,
                          amount: b.minor,
                          total: stats.spendTotalMinor,
                          maxVal: maxTag,
                          hidden: hidden,
                          color: Color(b.colorArgb)),
                      if (b != stats.tagSpends.last) const SizedBox(height: 13),
                    ],
                  ]),
                ),
              const SizedBox(height: 9),
              Text(
                'Transfers and balance corrections are excluded. Card purchases count on the purchase date; card payments are transfers and are not counted again.',
                style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
              ),
            ]),
          ),
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SectionHeader('Income vs spending'),
              SurfaceCard(
                padding: const EdgeInsets.all(15),
                child: _IncomeVsSpending(months: stats.months, hidden: hidden),
              ),
            ]),
          ),
          if (stats.largest.isNotEmpty) ...[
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
                      Container(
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
                              Text(
                                  '${repo.tagById(t.tagId)?.name ?? '—'} · ${t.source?.label ?? ''}',
                                  style: AppType.rowMeta),
                            ]),
                          ),
                          MoneyText(t.amount,
                              sign: SignMode.none, hidden: hidden, style: AppType.amount),
                        ]),
                      ),
                  ]),
                ),
              ]),
            ),
          ],
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SectionHeader('Credit cards'),
              SurfaceCard(
                padding: const EdgeInsets.all(15),
                child: Column(children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text('Total utilisation',
                        style: AppType.sans(12.5, color: AppColors.textSecondary)),
                    Text('${stats.cardUtilPct}% of ${MoneyFormatter.magnitude(Money(stats.cardLimitMinor))}',
                        style: AppType.sans(13, weight: FontWeight.w600, numeric: true)),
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
            ]),
          ),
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

class _NetWorthHero extends StatelessWidget {
  const _NetWorthHero({required this.stats, required this.hidden});
  final Statistics stats;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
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
        Text('NET WORTH · ${stats.periodLabel.toUpperCase()}',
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
        SizedBox(
          height: 96,
          width: double.infinity,
          child: CustomPaint(painter: _SparklinePainter(series, maxV, minV)),
        ),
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
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter(this.series, this.maxV, this.minV);
  final List<int> series;
  final int maxV;
  final int minV;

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
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter old) => old.series != series;
}

class _IncomeVsSpending extends StatelessWidget {
  const _IncomeVsSpending({required this.months, required this.hidden});
  final List<MonthFlow> months;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final maxV = months.fold<int>(1, (m, f) {
      final hi = f.incomeMinor > f.spendingMinor ? f.incomeMinor : f.spendingMinor;
      return hi > m ? hi : m;
    });
    return Column(children: [
      SizedBox(
        height: 120,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final m in months)
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  SizedBox(
                    height: 100,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        _bar(m.incomeMinor / maxV, AppColors.green),
                        const SizedBox(width: 3),
                        _bar(m.spendingMinor / maxV, AppColors.terracottaSoft),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(m.label, style: AppType.sans(10, weight: FontWeight.w500, color: AppColors.textTertiary)),
                ]),
              ),
          ],
        ),
      ),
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

  Widget _bar(double frac, Color color) => Container(
        width: 9,
        height: (frac.clamp(0, 1) * 100).toDouble(),
        decoration: BoxDecoration(
            color: color, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
      );

  Widget _legend(Color c, String label) => Row(children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 5),
        Text(label, style: AppType.sans(11, color: AppColors.textSecondary)),
      ]);
}

class _MiniCard extends StatelessWidget {
  const _MiniCard({required this.label, required this.value, required this.sub});
  final String label;
  final String value;
  final String sub;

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
        Text(value, style: AppType.sans(19, weight: FontWeight.w600, numeric: true)),
        const SizedBox(height: 2),
        Text(sub, style: AppType.sans(10.5, color: AppColors.textTertiary)),
      ]),
    );
  }
}

class _TagBar extends StatelessWidget {
  const _TagBar(
      {required this.label,
      required this.amount,
      required this.total,
      required this.maxVal,
      required this.hidden,
      required this.color});
  final String label;
  final int amount;
  final int total;
  final int maxVal;
  final bool hidden;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final pct = total == 0 ? 0 : (amount / total * 100).round();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(child: Text(label, style: AppType.sans(12.5, weight: FontWeight.w500))),
          MoneyText(Money(amount),
              sign: SignMode.none,
              hidden: hidden,
              style: AppType.sans(12.5, weight: FontWeight.w500, numeric: true)),
          const SizedBox(width: 4),
          Text('· $pct%', style: AppType.sans(12.5, color: AppColors.textTertiary, numeric: true)),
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
    ]);
  }
}
