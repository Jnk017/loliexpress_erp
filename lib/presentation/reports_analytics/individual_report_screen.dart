import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/report_format.dart';
import '../../models/report_period.dart';

class IndividualReportScreen extends StatefulWidget {
  const IndividualReportScreen({super.key});

  @override
  State<IndividualReportScreen> createState() => _IndividualReportScreenState();
}

class _IndividualReportScreenState extends State<IndividualReportScreen> {
  static const labels = {
    'financier': 'Caisse et change',
    'inventaire': 'Mouvements et inventaires',
    'ventes': 'Ventes et commandes',
    'clients': 'Portefeuille clients',
    'achats': 'Achats et fournisseurs',
    'livraisons': 'Livraisons et encaissements COD',
    'restaurant': 'Tickets et préparations',
    'commandes': 'Commandes',
    'documents': 'Documents',
    'paiements': 'Paiements',
  };
  final _client = Supabase.instance.client;
  late Future<List<String>> _tabs = _loadTabs();
  Future<Map>? _data;
  String? _tab;
  String _currency = 'CDF';
  String _period = 'Ce mois';
  int _offset = 0;

  Future<List<String>> _loadTabs() async {
    final tabs = List<String>.from(
        await _client.rpc('get_individual_report_tabs') as List);
    return tabs.where(labels.containsKey).toList();
  }

  void _load(String tab, {int offset = 0}) {
    final period = ReportPeriod.fromSelection(_period, DateTime.now());
    setState(() {
      _tab = tab;
      _offset = offset;
      _data = _client.rpc('get_individual_report', params: {
        'p_tab': tab,
        'p_start': period.accountingStartTimestamp,
        'p_end': period.accountingEndTimestamp,
        'p_currency': _currency,
        'p_offset': offset,
      }).then((data) => data as Map);
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Mes rapports'), actions: [
          IconButton(
            tooltip: 'Journal des opérations',
            onPressed: () => Navigator.pushNamed(context, '/operation-journal'),
            icon: const Icon(Icons.history_outlined),
          ),
        ]),
        body: SafeArea(
            child: FutureBuilder<List<String>>(
          future: _tabs,
          builder: (context, tabs) {
            if (tabs.hasError) {
              return Center(
                  child: TextButton(
                onPressed: () => setState(() => _tabs = _loadTabs()),
                child: const Text('Rapports indisponibles · Réessayer'),
              ));
            }
            if (!tabs.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (tabs.data!.isEmpty)
                  const ListTile(
                      title: Text('Aucun rapport individuel pour ce profil.')),
                for (final tab in tabs.data!)
                  ListTile(
                    selected: _tab == tab,
                    title: Text(labels[tab]!),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _load(tab),
                  ),
                if (_tab != null) ...[
                  Wrap(spacing: 24, children: [
                    DropdownButton<String>(
                      value: _period,
                      items: [
                        for (final period in [
                          "Aujourd'hui",
                          'Cette semaine',
                          'Ce mois'
                        ])
                          DropdownMenuItem(value: period, child: Text(period)),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        _period = value;
                        _load(_tab!);
                      },
                    ),
                    DropdownButton<String>(
                      value: _currency,
                      items: const [
                        DropdownMenuItem(value: 'CDF', child: Text('CDF')),
                        DropdownMenuItem(value: 'USD', child: Text('USD')),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        _currency = value;
                        _load(_tab!);
                      },
                    ),
                  ]),
                  FutureBuilder<Map>(
                    future: _data,
                    builder: (context, data) {
                      if (data.hasError) {
                        return TextButton(
                          onPressed: () => _load(_tab!, offset: _offset),
                          child: const Text(
                              'Impossible de charger ce rapport · Réessayer'),
                        );
                      }
                      if (data.connectionState != ConnectionState.done ||
                          !data.hasData) {
                        return const LinearProgressIndicator();
                      }
                      final result = data.data!;
                      final count = result['count'] as int;
                      final rows = result['rows'] as List;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ListTile(
                            title: Text(count == 0
                                ? 'Aucune donnée pour cette période'
                                : '$count résultats'),
                            subtitle: switch (_tab) {
                              'financier' => Text(
                                  'Entrées ${ReportFormat.money(result['incoming'] as num, _currency)} · Sorties ${ReportFormat.money(result['outgoing'] as num, _currency)}'),
                              'ventes' || 'achats' => Text(ReportFormat.money(
                                  result['total'] as num, _currency)),
                              _ => null,
                            },
                          ),
                          for (final row in rows)
                            ListTile(
                              title: Text(row['reference'] as String),
                              subtitle: Text(
                                  "${row['detail']} · ${ReportFormat.date(row['operation_date'])}"),
                              trailing: row['currency'] is String
                                  ? Text(ReportFormat.money(
                                      row['amount'] as num?,
                                      row['currency'] as String))
                                  : null,
                            ),
                          if (count > 50)
                            Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  TextButton(
                                      onPressed: _offset == 0
                                          ? null
                                          : () => _load(_tab!,
                                              offset: _offset - 50),
                                      child: const Text('Précédent')),
                                  TextButton(
                                      onPressed: _offset + rows.length >= count
                                          ? null
                                          : () => _load(_tab!,
                                              offset: _offset + 50),
                                      child: const Text('Suivant')),
                                ]),
                        ],
                      );
                    },
                  ),
                ],
              ],
            );
          },
        )),
      );
}
