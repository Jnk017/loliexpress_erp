import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

class CashCountGrid extends StatelessWidget {
  const CashCountGrid({
    super.key,
    required this.currency,
    required this.counts,
    required this.onChanged,
    this.onCleared,
    this.enabled = true,
    this.referenceCounts,
    this.availableCounts,
    this.title = 'Billetage encaissé',
  });

  final String currency;
  final Map<int, int> counts;
  final void Function(int denominationCents, int count) onChanged;
  final ValueChanged<int>? onCleared;
  final bool enabled;
  final Map<int, int>? referenceCounts;
  final Map<int, int>? availableCounts;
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

  static String summary(Object? value) {
    if (value is! List) return 'Indisponible';
    if (value.isEmpty) return 'Caisse vide';
    return value
        .whereType<Map>()
        .map((row) => '${row['quantity']} × ${row['denomination']}')
        .join(' · ');
  }

  static String money(num amount, String currency) =>
      '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: 2).format(amount)} $currency';

  @override
  Widget build(BuildContext context) => ExpansionTile(
        initiallyExpanded: true,
        tilePadding: EdgeInsets.zero,
        title: Text('$title · $currency'),
        subtitle: Text('Total ${money(total(counts) / 100, currency)}'),
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final textScale = MediaQuery.textScalerOf(context).scale(1);
              final columns = constraints.maxWidth >= 480 && textScale <= 1.2
                  ? 3
                  : constraints.maxWidth >= 235 && textScale <= 1.5
                      ? 2
                      : 1;
              const gap = 8.0;
              final width =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              final theme = Theme.of(context);
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final denomination
                      in denominations[currency] ?? const <int>[])
                    SizedBox(
                      width: width,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                money(denomination / 100, currency),
                                style: theme.textTheme.labelMedium,
                              ),
                              const SizedBox(height: 4),
                              if (referenceCounts case final reference?)
                                Text(
                                  'Théorique ${reference[denomination] ?? 0} · Écart ${counts.containsKey(denomination) ? (counts[denomination]! - (reference[denomination] ?? 0)).toString() : "—"}',
                                ),
                              if (availableCounts case final available?)
                                Text(
                                    'Disponibles · ${available[denomination] ?? 0}'),
                              TextFormField(
                                key: ValueKey((title, currency, denomination)),
                                initialValue:
                                    counts[denomination]?.toString() ?? '',
                                enabled: enabled,
                                keyboardType: TextInputType.number,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(5),
                                  if (availableCounts case final available?)
                                    TextInputFormatter.withFunction(
                                      (previous, next) =>
                                          (int.tryParse(next.text) ?? 0) <=
                                                  (available[denomination] ?? 0)
                                              ? next
                                              : previous,
                                    ),
                                ],
                                decoration: const InputDecoration(
                                  labelText: 'Qté',
                                  isDense: true,
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                ),
                                onChanged: (value) {
                                  final count = int.tryParse(value);
                                  if (count == null && onCleared != null) {
                                    onCleared!(denomination);
                                  } else {
                                    onChanged(denomination, count ?? 0);
                                  }
                                },
                              ),
                              const SizedBox(height: 4),
                              Text(
                                money(
                                  denomination *
                                      (counts[denomination] ?? 0) /
                                      100,
                                  currency,
                                ),
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      );
}

class CashChangePreview extends StatefulWidget {
  const CashChangePreview({
    super.key,
    required this.currency,
    required this.due,
  });

  final String currency;
  final num due;

  @override
  State<CashChangePreview> createState() => _CashChangePreviewState();
}

class _CashChangePreviewState extends State<CashChangePreview> {
  final _notes = <int, int>{};

  @override
  Widget build(BuildContext context) {
    final received = CashCountGrid.total(_notes);
    final difference = received - (widget.due * 100).round();
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: ExpansionTile(
          title: const Text('Calculer la monnaie'),
          subtitle: Text(
            received == 0
                ? 'Billetage de préparation'
                : difference >= 0
                    ? 'Monnaie à rendre : ${CashCountGrid.money(difference / 100, widget.currency)}'
                    : 'Reste à recevoir : ${CashCountGrid.money(-difference / 100, widget.currency)}',
          ),
          tilePadding: EdgeInsets.zero,
          children: [
            const Text('L’encaissement se valide depuis la facture.'),
            CashCountGrid(
              currency: widget.currency,
              counts: _notes,
              title: 'Billets et pièces remis',
              onChanged: (denomination, count) =>
                  setState(() => _notes[denomination] = count),
            ),
          ],
        ),
      ),
    );
  }
}

Future<List<Map<String, num>>?> confirmCashDenominations(
  BuildContext context, {
  required String currency,
  required num amount,
  required String title,
}) {
  final counts = <int, int>{};
  return showDialog<List<Map<String, num>>>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (_, update) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: SizedBox(
            width: 420,
            height: 420,
            child: SingleChildScrollView(
                child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                    'Montant attendu · ${CashCountGrid.money(amount, currency)}'),
                CashCountGrid(
                  currency: currency,
                  title: 'Coupures comptées',
                  counts: counts,
                  onChanged: (denomination, quantity) =>
                      update(() => counts[denomination] = quantity),
                ),
              ],
            ))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: CashCountGrid.total(counts) == (amount * 100).round()
                ? () => Navigator.pop(dialog, CashCountGrid.payload(counts))
                : null,
            child: const Text('Confirmer le billetage'),
          ),
        ],
      ),
    ),
  );
}
