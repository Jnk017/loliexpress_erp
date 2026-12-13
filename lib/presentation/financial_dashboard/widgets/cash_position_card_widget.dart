import 'package:flutter/material.dart';

import '../../../models/report_format.dart';

class CashPositionCardWidget extends StatelessWidget {
  const CashPositionCardWidget(
      {super.key, required this.accounts, required this.onTap});

  final List<Map<String, dynamic>> accounts;
  final VoidCallback onTap;

  static const channels = [
    ('cash', 'Caisse', Icons.payments_outlined),
    ('bank_transfer', 'Banque', Icons.account_balance_outlined),
    ('mobile_money', 'Mobile Money', Icons.phone_android_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                    child: Text('Trésorerie totale',
                        style: theme.textTheme.titleMedium)),
                const Icon(Icons.chevron_right),
              ]),
              if (accounts.isEmpty)
                const Text('Aucun compte actif dans votre périmètre.')
              else
                for (final currency in ['CDF', 'USD'])
                  if (accounts
                      .any((account) => account['currency'] == currency))
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _currency(context, colors, currency),
                    ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _currency(BuildContext context, ColorScheme colors, String currency) {
    final theme = Theme.of(context);
    final rows = accounts.where((account) => account['currency'] == currency);
    final totals = <String, num>{};
    for (final row in rows) {
      final channel = row['channel'] as String;
      totals.update(channel, (balance) => balance + (row['balance'] as num),
          ifAbsent: () => row['balance'] as num);
    }
    final total = totals.values.fold<num>(0, (sum, value) => sum + value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(ReportFormat.money(total, currency),
            style: theme.textTheme.titleLarge?.copyWith(
              color: total == 0 ? colors.onSurfaceVariant : null,
              fontFeatures: const [FontFeature.tabularFigures()],
            )),
        if (totals.values.any((value) => value != 0))
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              for (final (key, label, icon) in channels)
                if ((totals[key] ?? 0) != 0)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 16, color: colors.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Flexible(
                        child: Text(
                      '$label · ${ReportFormat.money(totals[key], currency)}',
                      style: theme.textTheme.bodySmall,
                    )),
                  ]),
            ],
          ),
      ],
    );
  }
}
