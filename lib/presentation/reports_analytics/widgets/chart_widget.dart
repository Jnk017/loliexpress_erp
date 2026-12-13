import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../theme/app_theme.dart';

class ChartWidget extends StatelessWidget {
  const ChartWidget({super.key, required this.title, this.data = const []});
  final String title;
  final List<dynamic> data;

  static const _palette = [
    AppTheme.loliexpressRed,
    Color(0xff415a83),
    Color(0xff397a68),
    Color(0xff82609a),
    Color(0xff9b6636),
    Color(0xff63728b),
  ];

  static String? _dayLabel(Object? value) {
    if (value == null) return null;
    final date = DateTime.tryParse(value.toString());
    if (date == null) return value.toString();
    const months = [
      'Janv.',
      'Févr.',
      'Mars',
      'Avr.',
      'Mai',
      'Juin',
      'Juil.',
      'Août',
      'Sept.',
      'Oct.',
      'Nov.',
      'Déc.',
    ];
    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final amounts = <String, double>{};
    for (final row in data.whereType<Map>()) {
      final amount = row['amount'] ?? row['quantity'] ?? row['revenue'];
      if (amount is! num || !amount.isFinite || amount <= 0) continue;
      final label = (row['label'] ??
              row['product'] ??
              row['name'] ??
              _dayLabel(row['date']) ??
              'Autres')
          .toString();
      amounts.update(label, (sum) => sum + amount.toDouble(),
          ifAbsent: () => amount.toDouble());
    }
    final ranked = amounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final slices = [
      ...ranked.take(ranked.length > 6 ? 5 : 6),
      if (ranked.length > 6)
        MapEntry('Autres',
            ranked.skip(5).fold<double>(0, (total, row) => total + row.value)),
    ];
    final total = slices.fold<double>(0, (sum, row) => sum + row.value);
    final number = NumberFormat.decimalPattern('fr');
    return Card(
        child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        if (slices.isEmpty)
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: Text('Aucune donnée pour cette période')))
        else ...[
          SizedBox(
              height: 180,
              child: PieChart(PieChartData(
                centerSpaceRadius: 30,
                sectionsSpace: 2,
                sections: [
                  for (final (i, row) in slices.indexed)
                    PieChartSectionData(
                        value: row.value,
                        color: _palette[i],
                        radius: 50,
                        showTitle: false)
                ],
              ))),
          for (final (i, row) in slices.indexed)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Icon(Icons.circle, color: _palette[i], size: 10),
                  const SizedBox(width: 8),
                  Expanded(child: Text(row.key)),
                  Text(
                      '${number.format(row.value)} · ${(row.value / total * 100).toStringAsFixed(1)} %'),
                ])),
        ],
      ]),
    ));
  }
}
