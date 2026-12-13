import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../theme/app_theme.dart';
import '../../../models/report_format.dart';

class ChartWidget extends StatefulWidget {
  const ChartWidget(
      {super.key,
      required this.title,
      this.data = const [],
      this.currency,
      this.onDrillDown,
      this.emptyMessage = 'Aucune donnée pour cette période.'});

  final String title;
  final List<dynamic> data;
  final String? currency;
  final ValueChanged<String>? onDrillDown;
  final String emptyMessage;

  @override
  State<ChartWidget> createState() => _ChartWidgetState();
}

class _ChartWidgetState extends State<ChartWidget> {
  String? _highlight;

  static const _palette = [
    AppTheme.loliexpressRed,
    Color(0xff415a83),
    Color(0xff397a68),
    Color(0xff82609a),
    Color(0xff9b6636),
    Color(0xff63728b),
  ];

  @override
  Widget build(BuildContext context) {
    final amounts = <String, double>{};
    for (final row in widget.data.whereType<Map>()) {
      final amount = row['amount'] ?? row['quantity'] ?? row['revenue'];
      if (amount is! num || !amount.isFinite || amount <= 0) continue;
      final label = (row['label'] ??
              row['product'] ??
              row['name'] ??
              (row['date'] == null ? null : ReportFormat.date(row['date'])) ??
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
    String details(MapEntry<String, double> row) =>
        '${widget.currency == null ? number.format(row.value) : ReportFormat.money(row.value, widget.currency!)} · ${ReportFormat.percent(row.value / total * 100)}';
    final highlighted =
        slices.where((entry) => entry.key == _highlight).firstOrNull;
    return Card(
        child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
        if (slices.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(children: [
              CircleAvatar(
                radius: 24,
                backgroundColor:
                    Theme.of(context).colorScheme.surfaceContainerHighest,
                foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
                child: const Icon(Icons.insert_chart_outlined),
              ),
              const SizedBox(height: 12),
              Text(widget.emptyMessage, textAlign: TextAlign.center),
            ]),
          )
        else if (slices.length == 1)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Column(children: [
              Text(slices.single.key,
                  style: Theme.of(context).textTheme.titleMedium),
              Text(details(slices.single),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall),
              if (widget.onDrillDown != null)
                TextButton.icon(
                  icon: const Icon(Icons.list_alt_outlined),
                  label: const Text('Voir les opérations'),
                  onPressed: () => widget.onDrillDown!(slices.single.key),
                ),
            ]),
          )
        else ...[
          SizedBox(
              height: 180,
              child: PieChart(PieChartData(
                centerSpaceRadius: 30,
                sectionsSpace: 2,
                pieTouchData: PieTouchData(touchCallback: (event, response) {
                  if (event is! FlPointerHoverEvent && event is! FlTapUpEvent) {
                    return;
                  }
                  final index =
                      response?.touchedSection?.touchedSectionIndex ?? -1;
                  final label = index >= 0 && index < slices.length
                      ? slices[index].key
                      : null;
                  if (label != _highlight) setState(() => _highlight = label);
                  if (event is FlTapUpEvent && label != null) {
                    widget.onDrillDown?.call(label);
                  }
                }),
                sections: [
                  for (final (i, row) in slices.indexed)
                    PieChartSectionData(
                        value: row.value,
                        color: _palette[i],
                        radius: _highlight == row.key ? 54 : 50,
                        showTitle: false)
                ],
              ))),
          if (highlighted != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
              title: Text(highlighted.key),
              subtitle: Text(details(highlighted)),
              trailing: widget.onDrillDown == null
                  ? null
                  : IconButton(
                      tooltip: 'Voir les transactions',
                      onPressed: () => widget.onDrillDown!(highlighted.key),
                      icon: const Icon(Icons.chevron_right),
                    ),
            ),
          for (final (i, row) in slices.indexed)
            ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.circle, color: _palette[i], size: 10),
              title: Text(row.key),
              subtitle: Text(details(row)),
              onTap: widget.onDrillDown == null
                  ? null
                  : () => widget.onDrillDown!(row.key),
              trailing: widget.onDrillDown == null
                  ? null
                  : const Icon(Icons.chevron_right),
            ),
        ],
      ]),
    ));
  }
}
