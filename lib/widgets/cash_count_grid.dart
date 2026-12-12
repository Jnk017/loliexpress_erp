import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

class CashCountGrid extends StatelessWidget {
  const CashCountGrid(
      {super.key,
      required this.currency,
      required this.counts,
      required this.onChanged,
      this.enabled = true,
      this.title = 'Billetage encaissé'});

  final String currency;
  final Map<int, int> counts;
  final void Function(int denominationCents, int count) onChanged;
  final bool enabled;
  final String title;

  static const denominations = {
    'USD': [10000, 5000, 2000, 1000, 500, 200, 100, 50, 25, 10, 5, 1],
    'CDF': [2000000, 1000000, 500000, 100000, 50000, 20000, 10000, 5000],
  };

  static int total(Map<int, int> values) =>
      values.entries.fold(0, (sum, e) => sum + e.key * e.value);

  static List<Map<String, num>> payload(Map<int, int> values) => [
        for (final e in values.entries)
          if (e.value > 0) {'denomination': e.key / 100, 'quantity': e.value},
      ];

  static String money(num amount, String currency) =>
      '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: 2).format(amount)} $currency';

  @override
  Widget build(BuildContext context) => ExpansionTile(
        initiallyExpanded: true,
        tilePadding: EdgeInsets.zero,
        title: Text('$title · $currency'),
        subtitle: Text('Total ${money(total(counts) / 100, currency)}'),
        children: [
          for (final denomination in denominations[currency] ?? const <int>[])
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(child: Text(money(denomination / 100, currency))),
                  SizedBox(
                      width: 76,
                      child: TextFormField(
                        key: ValueKey((title, currency, denomination)),
                        initialValue: counts[denomination]?.toString() ?? '',
                        enabled: enabled,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(5)
                        ],
                        decoration: const InputDecoration(
                            labelText: 'Quantité', isDense: true),
                        onChanged: (value) =>
                            onChanged(denomination, int.tryParse(value) ?? 0),
                      )),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(
                          money(
                              denomination * (counts[denomination] ?? 0) / 100,
                              currency),
                          textAlign: TextAlign.end)),
                ])),
        ],
      );
}
