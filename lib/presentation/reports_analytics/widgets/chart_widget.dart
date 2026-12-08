import 'package:flutter/material.dart';
import 'package:sizer/sizer.dart';
import 'package:fl_chart/fl_chart.dart';

import '../../../theme/app_theme.dart';

class ChartWidget extends StatelessWidget {
  final String title;
  final String chartType;
  final List<dynamic> data;

  const ChartWidget({
    super.key,
    required this.title,
    required this.chartType,
    this.data = const [],
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final positive = AppTheme.positive(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(title,
                      style: Theme.of(context).textTheme.titleMedium),
                ),
                if (data.isNotEmpty)
                  Container(
                    padding:
                        EdgeInsets.symmetric(horizontal: 2.w, vertical: 0.5.h),
                    decoration: BoxDecoration(
                      color: positive.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12.0),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.sync,
                          size: 12.sp,
                          color: positive,
                        ),
                        SizedBox(width: 1.w),
                        Text(
                          'Live',
                          style: TextStyle(
                            fontSize: 10.sp,
                            color: positive,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            SizedBox(height: 2.h),
            SizedBox(
              height: 25.h,
              child: data.isEmpty
                  ? Center(
                      child: Text(
                        'Aucune donnée disponible',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    )
                  : chartType == 'line'
                      ? _buildLineChart(colors.primary)
                      : _buildBarChart(colors.primary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLineChart(Color accent) {
    return LineChart(
      LineChartData(
        gridData: FlGridData(show: false),
        titlesData: FlTitlesData(show: false),
        borderData: FlBorderData(show: false),
        lineBarsData: [
          LineChartBarData(
            spots: _generateLineSpots(),
            isCurved: true,
            color: accent,
            barWidth: 3,
            isStrokeCapRound: true,
            dotData: FlDotData(show: false),
            belowBarData: BarAreaData(
              show: true,
              color: accent.withValues(alpha: 0.12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBarChart(Color accent) {
    return BarChart(
      BarChartData(
        gridData: FlGridData(show: false),
        titlesData: FlTitlesData(show: false),
        borderData: FlBorderData(show: false),
        barGroups: _generateBarGroups(accent),
      ),
    );
  }

  List<FlSpot> _generateLineSpots() {
    if (data.isEmpty) {
      return List.generate(7, (i) => FlSpot(i.toDouble(), (i * 10).toDouble()));
    }

    return data
        .asMap()
        .entries
        .map((entry) {
          final amount = entry.value['amount'] is num
              ? (entry.value['amount'] as num).toDouble()
              : 0.0;
          return FlSpot(entry.key.toDouble(), amount);
        })
        .take(20)
        .toList();
  }

  List<BarChartGroupData> _generateBarGroups(Color accent) {
    if (data.isEmpty) {
      return List.generate(
        5,
        (i) => BarChartGroupData(
          x: i,
          barRods: [
            BarChartRodData(
              toY: (i + 1) * 20.0,
              color: accent,
              width: 12,
              borderRadius: BorderRadius.circular(4.0),
            ),
          ],
        ),
      );
    }

    return data
        .asMap()
        .entries
        .map((entry) {
          final quantity = entry.value['quantity'] is num
              ? (entry.value['quantity'] as num).toDouble()
              : 0.0;
          return BarChartGroupData(
            x: entry.key,
            barRods: [
              BarChartRodData(
                toY: quantity,
                color: accent,
                width: 12,
                borderRadius: BorderRadius.circular(4.0),
              ),
            ],
          );
        })
        .take(10)
        .toList();
  }
}
