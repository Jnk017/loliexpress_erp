import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/report_format.dart';
import '../models/report_period.dart';
import '../services/currency_service.dart';
import '../services/financial_dashboard_service.dart';
import '../services/role_service.dart';
import 'forex_action.dart';

class ManagementOverview extends StatefulWidget {
  const ManagementOverview({super.key});

  @override
  State<ManagementOverview> createState() => _ManagementOverviewState();
}

class _ManagementOverviewState extends State<ManagementOverview> {
  final _currency = CurrencyService.instance;
  final _roles = RoleService.instance;
  final _number = NumberFormat.decimalPattern('fr');
  late var _quote = _currency.loadExchangeQuote();
  late final _report = FinancialDashboardService().load(
    ReportPeriod.fromSelection('Ce mois', DateTime.now()),
    'CDF',
    includePosition: false,
  );

  void _refreshQuote() {
    final refreshed = _currency.loadExchangeQuote();
    setState(() {
      _quote = refreshed;
    });
  }

  Future<void> _edit(({double buyer, double seller}) quote) async {
    var buyer = quote.buyer.toString();
    var seller = quote.seller.toString();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) {
        String? error;
        var busy = false;
        return StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('Fixer le taux USD/CDF'),
            scrollable: true,
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              TextFormField(
                initialValue: buyer,
                decoration: const InputDecoration(labelText: 'Taux acheteur'),
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (value) => buyer = value,
                enabled: !busy,
              ),
              TextFormField(
                initialValue: seller,
                decoration: const InputDecoration(labelText: 'Taux vendeur'),
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (value) => seller = value,
                enabled: !busy,
              ),
              if (error != null) Text(error!),
            ]),
            actions: [
              TextButton(
                  onPressed: busy ? null : () => Navigator.pop(context),
                  child: const Text('Annuler')),
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        final buy =
                            double.tryParse(buyer.trim().replaceAll(',', '.'));
                        final sell =
                            double.tryParse(seller.trim().replaceAll(',', '.'));
                        if (buy == null ||
                            sell == null ||
                            !buy.isFinite ||
                            !sell.isFinite ||
                            buy <= 0 ||
                            sell < buy) {
                          update(() => error =
                              'Saisissez deux taux valides. Le taux vendeur doit être au moins égal au taux acheteur.');
                          return;
                        }
                        update(() => busy = true);
                        try {
                          await _currency.saveExchangeQuote(buy, sell);
                          if (context.mounted) Navigator.pop(context, true);
                        } catch (_) {
                          if (context.mounted) {
                            update(() {
                              busy = false;
                              error =
                                  'Enregistrement des taux impossible. Réessayez.';
                            });
                          }
                        }
                      },
                child: const Text('Enregistrer'),
              ),
            ],
          ),
        );
      },
    );
    if (mounted && saved == true) _refreshQuote();
  }

  @override
  Widget build(BuildContext context) {
    final managesRates = _roles.hasPermission('fx.rates.manage');
    final setsRates = managesRates || _roles.hasPermission('fx.rates.set');
    return Column(children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FutureBuilder<({double buyer, double seller})?>(
            future: _quote,
            builder: (context, snapshot) {
              final quote = snapshot.data;
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Taux de change',
                        style: Theme.of(context).textTheme.titleMedium),
                    if (quote != null)
                      Text(
                          'Acheteur · ${_number.format(quote.buyer)} CDF   Vendeur · ${_number.format(quote.seller)} CDF')
                    else if (snapshot.connectionState == ConnectionState.done)
                      TextButton(
                          onPressed: _refreshQuote,
                          child: const Text('Taux indisponible · Réessayer')),
                    Wrap(spacing: 8, children: [
                      if (setsRates)
                        TextButton(
                            onPressed:
                                quote == null ? null : () => _edit(quote),
                            child: const Text('Fixer le taux')),
                      if (_roles.hasPermission('fx.counter'))
                        TextButton(
                          onPressed: quote == null
                              ? null
                              : () async {
                                  await showCashExchangeDialog(context,
                                      execute: managesRates);
                                },
                          child: Text(managesRates
                              ? 'Convertir'
                              : 'Demander une conversion'),
                        ),
                    ]),
                  ]);
            },
          ),
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Rapport de gestion du mois',
                style: Theme.of(context).textTheme.titleMedium),
            FutureBuilder<Map<String, dynamic>>(
              future: _report,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Text('Indicateurs indisponibles.');
                }
                if (snapshot.data == null) {
                  return const LinearProgressIndicator();
                }
                final report = snapshot.data!;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        'Revenu net HT · ${ReportFormat.money(report['revenue'] as num?, 'CDF')}'),
                    Text(
                        'Résultat net · ${ReportFormat.money(report['netProfit'] as num?, 'CDF')}'),
                  ],
                );
              },
            ),
            Wrap(spacing: 8, children: [
              TextButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, '/reports-analytics'),
                  child: const Text('Rapports et export PDF')),
              TextButton.icon(
                onPressed: () => Navigator.pushNamed(context, '/ai-assistant'),
                icon: const Icon(Icons.auto_awesome_outlined),
                label: const Text('Mariel'),
              ),
            ]),
          ]),
        ),
      ),
    ]);
  }
}
