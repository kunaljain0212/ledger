import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:intl/intl.dart';

import '../../../core/money/money.dart';
import '../../../core/money/money_formatter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../data/ledger_repository.dart';
import '../chart_tooltip.dart';
import 'net_worth_plot.dart';

class NetWorthChart extends StatefulWidget {
  const NetWorthChart({super.key, required this.stats, required this.hidden});

  final Statistics stats;
  final bool hidden;

  @override
  State<NetWorthChart> createState() => _NetWorthChartState();
}

class _NetWorthChartState extends State<NetWorthChart>
    with SingleTickerProviderStateMixin {
  static const _edgeWidth = 36.0;
  static const _edgeSpeed = 240.0;

  ScrollController? _scroll;
  late final Ticker _edgeTicker;
  Duration _lastTick = Duration.zero;
  NetWorthTimeline? _timeline;
  double? _scrubX;
  int? _selected;
  bool _resetViewport = false;

  @override
  void initState() {
    super.initState();
    _edgeTicker = createTicker(_scrollAtEdge);
  }

  @override
  void didUpdateWidget(covariant NetWorthChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.stats.months.lastOrNull?.label !=
            widget.stats.months.lastOrNull?.label ||
        oldWidget.stats.netWorthProjection.length !=
            widget.stats.netWorthProjection.length) {
      _selected = null;
      _stopScrubbing();
      _resetViewport = true;
    }
  }

  @override
  void dispose() {
    _edgeTicker.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  void _selectAt(double viewportX, {bool toggle = false}) {
    final timeline = _timeline;
    final scroll = _scroll;
    if (timeline == null || scroll == null || !scroll.hasClients) return;
    final index = timeline.nearest(viewportX + scroll.offset);
    final next = toggle && _selected == index ? null : index;
    if (next != _selected) setState(() => _selected = next);
  }

  void _scrubAt(double viewportX) {
    final timeline = _timeline!;
    _scrubX = viewportX.clamp(0.0, timeline.viewportWidth);
    _selectAt(_scrubX!);
    if (_edgeDirection(_scrubX!, timeline.viewportWidth) != 0) {
      if (!_edgeTicker.isActive) {
        _lastTick = Duration.zero;
        _edgeTicker.start();
      }
    } else {
      _edgeTicker.stop();
    }
  }

  double _edgeDirection(double x, double width) {
    if (x < _edgeWidth) return (x - _edgeWidth) / _edgeWidth;
    if (x > width - _edgeWidth) return (x - width + _edgeWidth) / _edgeWidth;
    return 0;
  }

  void _scrollAtEdge(Duration elapsed) {
    final scroll = _scroll;
    final x = _scrubX;
    if (scroll == null || !scroll.hasClients || x == null) return;
    final seconds = (elapsed - _lastTick).inMicroseconds / 1000000;
    _lastTick = elapsed;
    final position = scroll.position;
    final next =
        (position.pixels +
                seconds *
                    _edgeSpeed *
                    _edgeDirection(x, _timeline!.viewportWidth))
            .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (next != position.pixels) {
      scroll.jumpTo(next);
      _selectAt(x);
    } else if (seconds > 0) {
      _edgeTicker.stop();
    }
  }

  void _stopScrubbing() {
    _scrubX = null;
    _edgeTicker.stop();
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.stats.netWorthSeries;
    if (history.isEmpty) return const SizedBox.shrink();
    final projection = widget.stats.netWorthProjection;
    final labels = [
      for (final month in widget.stats.months) month.label,
      for (final point in projection) DateFormat('MMM yy').format(point.month),
    ];
    final amounts = [
      ...history,
      for (final point in projection) point.amountMinor,
    ];

    return LayoutBuilder(
      builder: (context, box) {
        final timeline = NetWorthTimeline(
          viewportWidth: box.maxWidth,
          amounts: amounts,
          actualCount: history.length,
          labelWidths: _labelWidths(context, labels),
        );
        _timeline = timeline;
        final scroll = _scroll ??= ScrollController(
          initialScrollOffset: timeline.initialOffset,
          keepScrollOffset: false,
        );
        if (_resetViewport) {
          _resetViewport = false;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && scroll.hasClients) {
              scroll.jumpTo(
                timeline.initialOffset.clamp(
                  0.0,
                  scroll.position.maxScrollExtent,
                ),
              );
            }
          });
        }
        final axisHeight = MediaQuery.textScalerOf(context).scale(14);
        final selected = _selected;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label:
                  'Net worth chart. Swipe to scroll. Tap or touch and hold to inspect.',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) =>
                    _selectAt(details.localPosition.dx, toggle: true),
                onLongPressStart: (details) =>
                    _scrubAt(details.localPosition.dx),
                onLongPressMoveUpdate: (details) =>
                    _scrubAt(details.localPosition.dx),
                onLongPressEnd: (_) => _stopScrubbing(),
                onLongPressCancel: _stopScrubbing,
                child: SizedBox(
                  key: const Key('statsNetWorthChart'),
                  height: netWorthChartHeight + 4 + axisHeight,
                  width: timeline.viewportWidth,
                  child: AnimatedBuilder(
                    animation: scroll,
                    child: SingleChildScrollView(
                      key: const Key('netWorthTimelineScroll'),
                      controller: scroll,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: timeline.contentWidth,
                        child: Column(
                          children: [
                            SizedBox(
                              height: netWorthChartHeight,
                              width: timeline.contentWidth,
                              child: CustomPaint(
                                painter: NetWorthPainter(
                                  points: timeline.points,
                                  actualCount: history.length,
                                  selected: selected,
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            SizedBox(
                              height: axisHeight,
                              child: Stack(
                                children: [
                                  for (final (i, point)
                                      in timeline.points.indexed)
                                    Positioned(
                                      left:
                                          point.dx -
                                          timeline.labelWidths[i] / 2,
                                      width: timeline.labelWidths[i],
                                      child: Text(
                                        labels[i],
                                        maxLines: 1,
                                        textAlign: TextAlign.center,
                                        style: _axisStyle(
                                          projected: i >= history.length,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    builder: (context, scrollView) {
                      final offset = scroll.hasClients
                          ? scroll.offset
                          : timeline.initialOffset;
                      final marker =
                          selected != null && selected < timeline.points.length
                          ? timeline.points[selected].translate(-offset, 0)
                          : null;
                      return Stack(
                        children: [
                          scrollView!,
                          if (marker != null &&
                              marker.dx >= 0 &&
                              marker.dx <= timeline.viewportWidth)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              height: netWorthChartHeight,
                              child: IgnorePointer(
                                child: CustomSingleChildLayout(
                                  delegate: ChartTooltipLayout(marker),
                                  child: _tooltip(
                                    selected!,
                                    labels,
                                    amounts,
                                    history.length,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            if (projection.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                'Projection',
                semanticsLabel: 'Projection based on recent complete months',
                style: _axisStyle(projected: true),
              ),
            ],
          ],
        );
      },
    );
  }

  List<double> _labelWidths(BuildContext context, List<String> labels) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    try {
      return [
        for (final label in labels)
          (() {
            painter.text = TextSpan(
              text: label,
              style: _axisStyle(projected: false),
            );
            painter.layout();
            return painter.width.ceilToDouble() + 2;
          })(),
      ];
    } finally {
      painter.dispose();
    }
  }

  TextStyle _axisStyle({required bool projected}) => AppType.sans(
    10,
    color: projected
        ? netWorthProjectionColor
        : AppColors.textOnInk.withValues(alpha: .65),
  );

  Widget _tooltip(
    int index,
    List<String> labels,
    List<int> amounts,
    int actualCount,
  ) {
    final label = labels[index];
    final projected = index >= actualCount;
    final heading = projected ? 'Projected · $label' : label;
    final value = widget.hidden
        ? MoneyFormatter.hiddenMask
        : MoneyFormatter.signed(
            Money(
              amounts[index],
              currency: widget.stats.summary.netWorth.currency,
            ),
          );
    final delta = index > 0
        ? chartDeltaVs(
            amounts[index],
            amounts[index - 1],
            labels[index - 1],
            hidden: widget.hidden,
          )
        : null;
    return ChartTooltipBubble(
      key: const Key('netWorthTooltip'),
      onInk: true,
      semanticsLabel:
          '${projected ? 'Projected net worth' : 'Net worth'} in $label: $value${delta != null ? '. $delta' : ''}',
      children: [
        Text(
          heading.toUpperCase(),
          style: AppType.sans(
            9.5,
            weight: FontWeight.w600,
            color: AppColors.textTertiary,
            letterSpacing: .8,
          ),
        ),
        const SizedBox(height: 2),
        Text(value, style: AppType.serif(19, color: AppColors.textPrimary)),
        if (delta != null) ...[
          const SizedBox(height: 2),
          Text(
            delta,
            style: AppType.sans(
              10.5,
              color: AppColors.textSecondary,
              numeric: true,
            ),
          ),
        ],
      ],
    );
  }
}
