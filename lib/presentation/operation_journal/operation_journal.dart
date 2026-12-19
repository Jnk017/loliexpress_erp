import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/report_format.dart';
import '../../models/report_period.dart';
import '../../services/role_service.dart';

class OperationJournalScreen extends StatefulWidget {
  const OperationJournalScreen({super.key, this.request});

  final Future<dynamic> Function(String function, Map<String, dynamic>? params)?
      request;

  @override
  State<OperationJournalScreen> createState() => _OperationJournalScreenState();
}

class _OperationJournalScreenState extends State<OperationJournalScreen> {
  static const _types = {
    'vente': 'Ventes',
    'achat': 'Achats',
    'facture': 'Factures',
    'encaissement': 'Encaissements',
    'decaissement': 'Décaissements',
    'ristourne': 'Ristournes',
    'change': 'Change',
    'rh': 'Personnel',
    'transfert': 'Transferts',
    'ajustement': 'Ajustements',
    'stock': 'Stock',
    'restaurant': 'Restaurant',
    'livraison': 'Livraisons',
    'comptabilite': 'Comptabilité',
    'ouverture_caisse': 'Ouverture de caisse',
    'fermeture_caisse': 'Fermeture de caisse',
    'transfert_caisse': 'Transfert de caisse',
    'tarif_negocie_propose': 'Tarification négociée proposée',
    'tarif_negocie_approuve': 'Tarification négociée approuvée',
    'tarif_negocie_rejete': 'Tarification négociée rejetée',
    'encaissement_restaurant': 'Encaissement restaurant',
  };
  Future<dynamic> _request(String function, [Map<String, dynamic>? params]) =>
      widget.request?.call(function, params) ??
      Supabase.instance.client.rpc(function, params: params);
  final _rows = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _sites = [], _actors = [];
  String? _type, _site, _actor, _currency;
  DateTimeRange? _period;
  bool _loading = false, _more = true;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    try {
      final data =
          await _request('get_operation_journal_filter_options') as Map;
      if (!mounted) return;
      setState(() {
        _sites = List<Map<String, dynamic>>.from(data['sites'] as List);
        _actors = List<Map<String, dynamic>>.from(data['actors'] as List);
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Filtres par site et auteur indisponibles.');
      }
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loading || !_more)) return;
    final generation = ++_generation;
    final cursor = reset ? null : _rows.lastOrNull;
    setState(() {
      if (reset) {
        _rows.clear();
        _more = true;
      }
      _loading = true;
      _error = null;
    });
    try {
      final range = _period;
      final period = range == null
          ? null
          : ReportPeriod.fromSelection('Personnalisé', DateTime.now(),
              customRange: range);
      final rows = await _request('get_operation_journal', {
        'p_start': period?.accountingStartTimestamp,
        'p_end': period?.accountingEndTimestamp,
        'p_type': _type,
        'p_site': _site,
        'p_actor': _actor,
        'p_currency': _currency,
        'p_before': cursor?['operation_date'],
        'p_before_id': cursor?['id'],
      }) as List;
      if (!mounted || generation != _generation) return;
      setState(() {
        _rows.addAll(List<Map<String, dynamic>>.from(rows));
        _more = rows.length == 50;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = 'Le journal est indisponible. Réessayez.';
      });
    }
  }

  Future<void> _choosePeriod() async {
    final today = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(today.year + 1, 12, 31),
      initialDateRange: _period,
    );
    if (!mounted || range == null) return;
    _period = range;
    await _load(reset: true);
  }

  Widget _select(String label, String? selected, Map<String, String> values,
          ValueChanged<String?> changed) =>
      SizedBox(
        width: 200,
        child: DropdownButtonFormField<String>(
          key: ValueKey((label, selected)),
          initialValue: selected ?? '',
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [
            const DropdownMenuItem(value: '', child: Text('Tous')),
            for (final item in values.entries)
              DropdownMenuItem(
                  value: item.key,
                  child: Text(item.value, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (value) {
            changed(value == '' ? null : value);
            _load(reset: true);
          },
        ),
      );

  String _stamp(Map<String, dynamic> row) {
    final value = row['operation_date'];
    final parsed = DateTime.tryParse(value.toString());
    if (parsed == null) return ReportFormat.date(value);
    return '${ReportFormat.date(parsed.toLocal().toIso8601String())} · ${DateFormat('HH:mm').format(parsed.toLocal())}';
  }

  String _direction(Map<String, dynamic> row) => switch (row['direction']) {
        'in' => 'Entrée',
        'out' => 'Sortie',
        _ => 'Interne',
      };

  String _typeLabel(Map<String, dynamic> row) =>
      _types[row['operation_type']] ?? row['operation_type'].toString();

  String _amount(Map<String, dynamic> row) {
    final amount = row['amount'];
    if (amount == null) return '';
    final value = amount is num ? amount : num.tryParse(amount.toString());
    return ReportFormat.money(value, row['currency']?.toString() ?? '');
  }

  void _open(Map<String, dynamic> row) {
    final entity = switch (row['source_table']) {
      'invoices' => 'invoice',
      'purchases' => 'purchase_order',
      'deliveries' => 'delivery',
      _ => null,
    };
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(row['reference_document'] as String),
        content:
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${_typeLabel(row)} · ${_direction(row)} · ${_amount(row)}'),
          Text(_stamp(row)),
          Text(row['impact_summary'] as String),
          Text('Auteur · ${row['actor_name'] ?? 'Non renseigné'}'),
          Text('Site · ${row['warehouse_name'] ?? 'Non renseigné'}'),
          for (final item in (row['metadata'] as Map? ?? {}).entries)
            if (item.value != null) Text('${item.key} · ${item.value}'),
          const SizedBox(height: 8),
          SelectableText(
              'Origine · ${row['source_table']} · ${row['source_id']}'),
        ]),
        actions: [
          if (entity != null &&
              RoleService.instance.canAccess('/documents-screen'))
            TextButton(
              onPressed: () {
                Navigator.pop(dialog);
                Navigator.pushNamed(context, '/documents-screen', arguments: {
                  'entityType': entity,
                  'entityId': row['source_id'],
                  'entityName': row['reference_document'],
                });
              },
              child: const Text('Documents d’origine'),
            ),
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Fermer')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Journal des opérations')),
        body: SafeArea(
            child: RefreshIndicator(
          onRefresh: () async {
            await _load(reset: true);
            await _loadOptions();
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(spacing: 8, children: [
                OutlinedButton.icon(
                  onPressed: _choosePeriod,
                  icon: const Icon(Icons.date_range_outlined),
                  label: Text(_period == null
                      ? 'Toutes les dates'
                      : '${ReportFormat.date(_period!.start.toIso8601String())} – ${ReportFormat.date(_period!.end.toIso8601String())}'),
                ),
                if (_period != null)
                  TextButton(
                      onPressed: () {
                        _period = null;
                        _load(reset: true);
                      },
                      child: const Text('Effacer la période')),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 12, runSpacing: 12, children: [
                _select('Type', _type, _types, (value) => _type = value),
                _select('Devise', _currency, const {'CDF': 'CDF', 'USD': 'USD'},
                    (value) => _currency = value),
                _select(
                    'Entrepôt',
                    _site,
                    {
                      for (final item in _sites)
                        item['id'] as String: item['name']?.toString() ?? 'Site'
                    },
                    (value) => _site = value),
                _select(
                    'Auteur',
                    _actor,
                    {
                      for (final item in _actors)
                        item['id'] as String: item['name'] as String
                    },
                    (value) => _actor = value),
              ]),
              const SizedBox(height: 16),
              if (_error case final error?)
                ListTile(
                    title: Text(error),
                    trailing: TextButton(
                        onPressed: () {
                          _load(reset: true);
                          _loadOptions();
                        },
                        child: const Text('Réessayer'))),
              if (!_loading && _rows.isEmpty && _error == null)
                const ListTile(
                    leading: Icon(Icons.history_outlined),
                    title: Text('Aucune opération pour ces filtres.')),
              for (final row in _rows)
                Card(
                    child: ListTile(
                  title:
                      Text('${_typeLabel(row)} · ${row['reference_document']}'),
                  subtitle: Text(
                      '${_stamp(row)} · ${_direction(row)}\n${row['impact_summary']} · ${row['actor_name'] ?? 'Auteur non renseigné'}'),
                  trailing: Text(_amount(row)),
                  onTap: () => _open(row),
                )),
              if (_loading)
                const LinearProgressIndicator()
              else if (_more && _rows.isNotEmpty)
                TextButton(
                    onPressed: _load, child: const Text('Charger la suite')),
            ],
          ),
        )),
      );
}
