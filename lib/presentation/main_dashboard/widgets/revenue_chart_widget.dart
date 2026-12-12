import 'package:flutter/material.dart';
import '../../reports_analytics/widgets/chart_widget.dart';

class RevenueChartWidget extends StatelessWidget {
  const RevenueChartWidget({super.key, required this.weeklyData});
  final List<Map<String, dynamic>> weeklyData;

  @override
  Widget build(BuildContext context) =>
      ChartWidget(title: 'Répartition des ventes par jour (CDF)', data: [
        for (final day in weeklyData)
          {'label': day['day'], 'amount': day['amount']}
      ]);
}
