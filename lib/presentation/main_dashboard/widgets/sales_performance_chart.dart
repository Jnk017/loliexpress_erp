import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../models/report_format.dart';

class SalesPerformanceChart extends StatelessWidget {
  const SalesPerformanceChart({super.key, required this.daily});

  final List<Map<String, dynamic>> daily;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = theme.textTheme.labelSmall;
    final today = DateTime.now().toUtc().add(const Duration(hours: 1));
    final end = math.max(2, today.day).toDouble();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Évolution des ventes livrées',
              style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (daily.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                  'Aucune commande livrée dans votre portefeuille ce mois-ci.'),
            ),
          for (final currency in ['CDF', 'USD'])
            if (daily.any((row) => row['currency'] == currency)) ...[
              Text(currency, style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
              SizedBox(
                height: 150,
                child: LineChart(LineChartData(
                  minX: 1,
                  maxX: end,
                  minY: 0,
                  borderData: FlBorderData(show: false),
                  gridData: const FlGridData(drawVerticalLine: false),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(),
                    rightTitles: const AxisTitles(),
                    leftTitles: AxisTitles(
                        sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 46,
                      maxIncluded: false,
                      getTitlesWidget: (value, _) => Text(
                          NumberFormat.compact(locale: 'fr').format(value),
                          style: label),
                    )),
                    bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 22,
                      interval: math.max(1, (today.day / 4).ceil()).toDouble(),
                      getTitlesWidget: (value, _) =>
                          Text('${value.toInt()}/${today.month}', style: label),
                    )),
                  ),
                  lineTouchData: LineTouchData(
                      touchTooltipData: LineTouchTooltipData(
                    fitInsideHorizontally: true,
                    getTooltipItems: (spots) => [
                      for (final spot in spots)
                        LineTooltipItem(ReportFormat.money(spot.y, currency),
                            const TextStyle(color: Colors.white)),
                    ],
                  )),
                  lineBarsData: [
                    LineChartBarData(
                      spots: _points(currency, today.day),
                      color: theme.colorScheme.primary,
                      barWidth: 2,
                      dotData: FlDotData(show: today.day == 1),
                    ),
                  ],
                )),
              ),
              const SizedBox(height: 8),
            ],
        ]),
      ),
    );
  }

  List<FlSpot> _points(String currency, int end) {
    final amounts = <int, double>{
      for (final row in daily)
        if (row['currency'] == currency)
          DateTime.parse(row['day'] as String).day:
              (row['amount'] as num).toDouble(),
    };
    return [
      for (var day = 1; day <= end; day++)
        FlSpot(day.toDouble(), amounts[day] ?? 0),
    ];
  }
}
