import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../models/report_format.dart';
import '../../../models/report_period.dart';
import '../../../theme/app_theme.dart';

class CashFlowChartWidget extends StatelessWidget {
  const CashFlowChartWidget({
    super.key,
    required this.data,
    required this.period,
    required this.currency,
  });

  final List<Map<String, dynamic>> data;
  final ReportPeriod period;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = [
      AppTheme.positive(context),
      AppTheme.loliexpressRed,
      theme.colorScheme.onSurface,
    ];
    final dayStart =
        DateTime.utc(period.start.year, period.start.month, period.start.day);
    final end = DateTime.utc(period.endExclusive.year,
        period.endExclusive.month, period.endExclusive.day);
    final days = end.difference(dayStart).inDays;
    final points = [<FlSpot>[], <FlSpot>[], <FlSpot>[]];
    final byDay = {for (final row in data) row['day']: row};
    final date = DateFormat('dd/MM');
    var net = 0.0;
    for (var index = 0; index < days; index++) {
      final key = dayStart
          .add(Duration(days: index))
          .toIso8601String()
          .split('T')
          .first;
      final row = byDay[key];
      final incoming = (row?['incoming'] as num?)?.toDouble() ?? 0;
      final outgoing = (row?['outgoing'] as num?)?.toDouble() ?? 0;
      net += incoming - outgoing;
      points[0].add(FlSpot(index.toDouble(), incoming));
      points[1].add(FlSpot(index.toDouble(), outgoing));
      points[2].add(FlSpot(index.toDouble(), net));
    }
    final values = points.expand((series) => series).map((point) => point.y);
    final low = values.fold<double>(0, math.min);
    final high = values.fold<double>(0, math.max);
    final yPadding = math.max(1.0, (high - low) * .08);
    const names = ['Entrées', 'Sorties', 'Solde cumulé'];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Flux de trésorerie · $currency',
              style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('Le solde cumulé des flux part de zéro au début de la période.',
              style: theme.textTheme.bodySmall),
          const SizedBox(height: 16),
          if (data.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Text(
                  'Aucune entrée ni sortie enregistrée dans cette devise sur la période.'),
            )
          else ...[
            Wrap(spacing: 14, runSpacing: 4, children: [
              for (var i = 0; i < names.length; i++)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.horizontal_rule, size: 16, color: palette[i]),
                  const SizedBox(width: 4),
                  Text(names[i], style: theme.textTheme.bodySmall),
                ]),
            ]),
            const SizedBox(height: 8),
            Text('Flux net de la période · ${ReportFormat.money(net, currency)}',
                style: theme.textTheme.labelMedium),
            const SizedBox(height: 12),
            SizedBox(
              height: 210,
              child: LineChart(LineChartData(
                minY: low - yPadding,
                maxY: high + yPadding,
                minX: 0,
                maxX: math.max(1, days - 1).toDouble(),
                borderData: FlBorderData(show: false),
                gridData: const FlGridData(drawVerticalLine: false),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(),
                  rightTitles: const AxisTitles(),
                  leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 51,
                    minIncluded: false,
                    maxIncluded: false,
                    getTitlesWidget: (value, _) => Text(
                      NumberFormat.compact(locale: 'fr').format(value),
                      style: theme.textTheme.labelSmall,
                    ),
                  )),
                  bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 26,
                    maxIncluded: days <= 4,
                    interval: math.max(1, (days / 4).ceil()).toDouble(),
                    getTitlesWidget: (value, _) => value >= days
                        ? const SizedBox.shrink()
                        : Text(
                            date.format(
                                dayStart.add(Duration(days: value.toInt()))),
                            style: theme.textTheme.labelSmall),
                  )),
                ),
                lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipItems: (spots) => [
                    for (final spot in spots)
                      LineTooltipItem(
                        '${names[spot.barIndex]} · ${ReportFormat.money(spot.y, currency)}',
                        const TextStyle(color: Colors.white),
                      ),
                  ],
                )),
                lineBarsData: [
                  for (var i = 0; i < points.length; i++)
                    LineChartBarData(
                        spots: points[i],
                        color: palette[i],
                        barWidth: 2,
                        dotData: FlDotData(show: days == 1)),
                ],
              )),
            ),
          ],
        ]),
      ),
    );
  }
}
