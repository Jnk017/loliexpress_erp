import 'package:flutter/material.dart';
import '../../reports_analytics/widgets/chart_widget.dart';

class CashFlowChartWidget extends StatelessWidget {
  const CashFlowChartWidget({super.key, required this.data});
  final List<Map<String, dynamic>> data;

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final currency in ['CDF', 'USD'])
          if (data.any((row) => row['currency'] == currency))
            ChartWidget(
                title: 'Flux de trésorerie · $currency',
                data:
                    data.where((row) => row['currency'] == currency).toList()),
        if (data.isEmpty) const ChartWidget(title: 'Flux de trésorerie'),
      ]);
}
