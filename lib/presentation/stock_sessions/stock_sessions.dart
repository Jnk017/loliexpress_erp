import '../../widgets/cash_count_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../services/daily_z_print_service.dart';
import '../cash_sessions/cash_sessions.dart';

class StockSessions extends StatefulWidget {
  const StockSessions(
      {super.key, this.site, this.review = false, this.allSites = false});
  final String? site;
  final bool review;
  final bool allSites;

  static Future<bool> isOpen(String site) async {
    try {
      return await Supabase.instance.client.rpc(
            'is_daily_stock_open',
            params: {'p_site': site},
          ) ==
          true;
    } catch (_) {
      return false;
    }
  }

  @override
  State<StockSessions> createState() => _StockSessionsState();
}

class _StockSessionsState extends State<StockSessions> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<List<Map<String, dynamic>>> _sessions = _load();
  bool _busy = false;

  Future<List<Map<String, dynamic>>> _load() async {
    var query = _db.from('daily_control_sessions').select(
          'id,warehouse_id,session_date,status,rejection_reason,opening_variance_reason,variance_reason,created_at,closing_requested_at,warehouse_locations(name),requester:user_profiles!daily_control_sessions_initiated_by_fkey(full_name)',
        );
    query = query.eq('kind', 'stock');
    if (widget.review) {
      query = query.inFilter('status', [
        'pending_opening_approval',
        'pending_closing_approval',
      ]);
    } else if (!widget.allSites) {
      query = query.eq('warehouse_id', widget.site!);
    }
    final rows = await query.order('session_date', ascending: false).limit(50);
    if (!widget.review || rows.isEmpty) return rows;
    final summaries = await _db.rpc(
      'list_stock_approval_totals',
      params: {'p_ids': rows.map((row) => row['id'] as String).toList()},
    );
    final summariesById = {
      for (final summary in List<Map<String, dynamic>>.from(summaries as List))
        summary['session_id']: summary,
    };
    return [
      for (final row in rows)
        {...row, 'approval_totals': summariesById[row['id']]},
    ];
  }

  Future<void> _open([Map<String, dynamic>? session]) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _StockSessionDetails(
          site: widget.site ?? session!['warehouse_id'] as String,
          session: session,
          review: widget.review,
        ),
      ),
    );
    if (mounted && changed == true) _refresh();
  }

  void _refresh() {
    setState(() {
      _sessions = _load();
    });
  }

  Future<void> _export(String id) async {
    setState(() => _busy = true);
    try {
      final report = await _db
          .rpc('get_daily_control_z', params: {'p_session': id}) as Map;
      final bytes = await buildStockZ(report);
      if (mounted) {
        await Printing.layoutPdf(
          name: 'Z-stock-${(report['session'] as Map)['session_date']}.pdf',
          onLayout: (_) async => bytes,
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Impossible d’ouvrir le rapport Z.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _label(Object? status) => switch (status) {
        'pending_opening_approval' => 'Ouverture à approuver',
        'pending_closing_approval' => 'Clôture à approuver',
        'open' => 'Stock ouvert',
        'closed' => 'Stock clôturé',
        'rejected' => 'Ouverture rejetée',
        _ => 'Statut indisponible',
      };

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title:
              Text(widget.review ? 'Approbations stock' : 'Sessions de stock'),
          actions: [
            IconButton(
              onPressed: _refresh,
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _sessions,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: _refresh,
                    child: const Text('Sessions indisponibles. Réessayer'),
                  ),
                );
              }
              final rows = snapshot.data!;
              final today = CashSessions.kinshasaDay(DateTime.now());
              final canOpen = !widget.review &&
                  !widget.allSites &&
                  !rows.any(
                    (row) =>
                        row['status'] != 'rejected' &&
                        (row['status'] != 'closed' ||
                            row['session_date'] == today),
                  );
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (canOpen)
                    FilledButton(
                      onPressed: () => _open(),
                      child: const Text('Ouvrir le stock'),
                    ),
                  if (!widget.review &&
                      !widget.allSites &&
                      !canOpen &&
                      rows.any(
                        (row) =>
                            row['status'] == 'closed' &&
                            row['session_date'] == today,
                      ))
                    const ListTile(
                      leading: Icon(Icons.lock_clock_outlined),
                      title: Text('Stock clôturé aujourd’hui — reprise à J+1'),
                      subtitle: Text(
                        'Une seule session de stock est autorisée par entrepôt et par jour.',
                      ),
                    ),
                  if (widget.review && rows.isEmpty)
                    const Text('Aucune demande de stock en attente.'),
                  for (final row in rows)
                    Card(
                      child: ListTile(
                        title: Text(_label(row['status'])),
                        subtitle: Text(
                          [
                            (row['warehouse_locations'] as Map?)?['name'],
                            row['session_date'],
                            if ((row['requester'] as Map?)?['full_name']
                                case final String author)
                              'Demandeur · $author',
                            _stockApprovalSummary(
                                row['approval_totals'] as Map?),
                            row['rejection_reason'],
                          ].whereType<String>().join('\n'),
                        ),
                        onTap: widget.review ? () => _open(row) : null,
                        trailing: switch (row['status']) {
                          'open' when !widget.allSites && !widget.review =>
                            TextButton(
                              onPressed: () => _open(row),
                              child: const Text('Clôturer'),
                            ),
                          'closed' => IconButton(
                              onPressed: _busy
                                  ? null
                                  : () => _export(row['id'] as String),
                              tooltip: 'Imprimer le PDF Z stock',
                              icon: const Icon(Icons.picture_as_pdf_outlined),
                            ),
                          _ => widget.review
                              ? const Icon(Icons.chevron_right)
                              : null,
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
}

class _StockSessionDetails extends StatefulWidget {
  const _StockSessionDetails({
    required this.site,
    required this.session,
    required this.review,
  });
  final String site;
  final Map<String, dynamic>? session;
  final bool review;

  @override
  State<_StockSessionDetails> createState() => _StockSessionDetailsState();
}

class _StockSessionDetailsState extends State<_StockSessionDetails> {
  SupabaseClient get _db => Supabase.instance.client;
  late final bool _opening = widget.session == null ||
      widget.session!['status'] == 'pending_opening_approval';
  late final String _id = widget.session?['id'] as String? ?? newRequestId();
  late final Future<List<Map<String, dynamic>>> _items = _load();
  final _counts = <String, int>{};
  String? _reason;
  String? _responsible;
  late final Future<List<Map<String, dynamic>>> _responsibles = _db.rpc(
      'list_stock_count_responsibles',
      params: {'p_site': widget.site}).select();
  String? _error;
  bool _busy = false;

  Future<List<Map<String, dynamic>>> _load() async {
    if (widget.review) {
      return _db
          .rpc('list_daily_stock_review', params: {'p_session': _id}).select();
    }
    final products = <Map<String, dynamic>>[];
    // Page by the stable stock row ID to cover warehouses above the API row limit.
    for (var offset = 0;; offset += 500) {
      final page = await _db
          .rpc('list_daily_stock_count', params: {'p_site': widget.site})
          .select()
          .order('id')
          .range(offset, offset + 499);
      products.addAll(page);
      if (page.length < 500) break;
    }
    return products;
  }

  Future<void> _act({bool? approve}) async {
    var rejection = '';
    if (approve == false) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, refresh) => AlertDialog(
            title: const Text('Rejeter la demande de stock'),
            content: TextField(
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Motif obligatoire'),
              onChanged: (value) => refresh(() => rejection = value.trim()),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Annuler'),
              ),
              FilledButton(
                onPressed: rejection.isEmpty
                    ? null
                    : () => Navigator.pop(dialog, true),
                child: const Text('Confirmer le rejet'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final rpc = switch ((widget.review, _opening)) {
      (true, true) => 'review_daily_control_opening',
      (true, false) => 'review_daily_control_closing',
      (false, _) => 'submit_stock_session_count',
    };
    try {
      await _db.rpc(
        rpc,
        params: {
          'p_id': _id,
          if (widget.review) ...{
            'p_approve': approve,
            if (approve == false)
              (_opening ? 'p_rejection' : 'p_reason'): rejection,
          } else ...{
            'p_site': widget.site,
            'p_opening': _opening,
            'p_counts': _counts,
            'p_reason': _reason,
            'p_responsible': _responsible,
          },
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error is PostgrestException && error.code == '22023'
              ? error.message
              : 'Action indisponible. Vérifiez le périmètre et actualisez la session.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(_opening ? 'Ouverture du stock' : 'Clôture du stock'),
        ),
        body: SafeArea(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _items,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('Comptage indisponible.'));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final items = snapshot.data!;
              final variance = !widget.review &&
                  items.any(
                    (row) =>
                        _counts.containsKey(row['product_id']) &&
                        _counts[row['product_id']] != row['quantity'],
                  );
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (widget.review) ...[
                    if ((widget.session?['warehouse_locations']
                            as Map?)?['name']
                        case final String site)
                      Text(site),
                    if ((widget.session?['requester'] as Map?)?['full_name']
                        case final String author)
                      Text('Demandeur · $author'),
                    if (widget.session?[
                            _opening ? 'created_at' : 'closing_requested_at']
                        case final String date)
                      Text(
                        'Soumise le ${DateTime.tryParse(date)?.toLocal().toString().substring(0, 16) ?? date}',
                      ),
                    if (_stockApprovalSummary(
                      widget.session?['approval_totals'] as Map?,
                    )
                        case final String summary)
                      Text(summary),
                  ],
                  if (items.isEmpty) const Text('Aucun produit à compter.'),
                  for (final row in items) _product(row),
                  if (variance) ...[
                    DropdownButtonFormField<String>(
                      initialValue: _reason,
                      decoration: const InputDecoration(
                        labelText: 'Motif de l’écart',
                      ),
                      items: const [
                        DropdownMenuItem(value: 'casse', child: Text('Casse')),
                        DropdownMenuItem(
                          value: 'erreur_saisie',
                          child: Text('Erreur de saisie'),
                        ),
                        DropdownMenuItem(value: 'vol', child: Text('Vol')),
                        DropdownMenuItem(value: 'autre', child: Text('Autre')),
                      ],
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _reason = value),
                    ),
                    FutureBuilder<List<Map<String, dynamic>>>(
                      future: _responsibles,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return const Text(
                              'Responsables du site indisponibles.');
                        }
                        if (!snapshot.hasData) {
                          return const LinearProgressIndicator();
                        }
                        final people = snapshot.data!;
                        if (people.isEmpty) {
                          return const Text(
                              'Aucun responsable actif sur ce site.');
                        }
                        return DropdownButtonFormField<String>(
                          initialValue: _responsible,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Responsable du site',
                          ),
                          items: [
                            for (final person in people)
                              DropdownMenuItem(
                                value: person['id'] as String,
                                child: Text(person['full_name'] as String),
                              ),
                          ],
                          onChanged: _busy
                              ? null
                              : (value) => setState(() => _responsible = value),
                        );
                      },
                    ),
                  ],
                  if (_error != null)
                    Text(
                      _error!,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  const SizedBox(height: 16),
                  if (widget.review)
                    Wrap(
                      spacing: 12,
                      children: [
                        OutlinedButton(
                          onPressed: _busy ? null : () => _act(approve: false),
                          child: const Text('Rejeter'),
                        ),
                        FilledButton(
                          onPressed: _busy ? null : () => _act(approve: true),
                          child: const Text('Approuver'),
                        ),
                      ],
                    )
                  else
                    FilledButton(
                      onPressed: _busy ||
                              _counts.length != items.length ||
                              variance &&
                                  (_reason == null || _responsible == null)
                          ? null
                          : _act,
                      child: const Text('Soumettre au Comptable'),
                    ),
                ],
              );
            },
          ),
        ),
      );

  Widget _product(Map<String, dynamic> row) {
    final id = row['product_id'] as String;
    final product = row['products'] as Map?;
    final unit = product?['unit_of_measure'] ?? 'unité';
    final expected = (widget.review
            ? row[_opening ? 'opening_theoretical' : 'closing_theoretical']
            : row['quantity']) as int? ??
        0;
    final actual = widget.review
        ? row[_opening ? 'opening_quantity' : 'closing_quantity'] as int?
        : _counts[id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${product?['name'] ?? 'Produit'} · $unit'),
          Text('Théorique · $expected'),
          if (widget.review)
            Text('Compté · ${actual ?? 'Indisponible'}')
          else
            TextFormField(
              key: ValueKey(id),
              initialValue: actual?.toString(),
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Quantité physique'),
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(10),
              ],
              onChanged: (value) => setState(() {
                final count = int.tryParse(value);
                if (count == null || count > 2147483647) {
                  _counts.remove(id);
                } else {
                  _counts[id] = count;
                }
              }),
            ),
          if (actual != null) Text('Écart · ${actual - expected} $unit'),
          if (actual != null && actual != expected)
            Text(
              row['unit_cost_cdf'] is num
                  ? 'Valorisation au CMP · ${((actual - expected) * (row['unit_cost_cdf'] as num)).toStringAsFixed(2)} CDF'
                  : 'Valorisation au CMP indisponible',
            ),
          if (!widget.review && actual != null && actual != expected)
            const Text('Responsable du comptage · votre compte'),
        ],
      ),
    );
  }
}

Future<Uint8List> buildStockZ(Map report) => buildDailyZ(report, cash: false);

String? _stockApprovalSummary(Map? row) {
  if (row == null) return null;
  String money(String key) => row[key] is num
      ? CashCountGrid.money(row[key] as num, 'CDF')
      : 'CMP indisponible';
  return "${row['product_count']} produit(s) · Théorique ${money('theoretical_cdf')}\n"
      "Compté ${money('counted_cdf')} · Écart ${money('variance_cdf')}";
}
