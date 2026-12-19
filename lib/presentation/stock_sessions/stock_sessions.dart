import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pdf;
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../cash_sessions/cash_sessions.dart';

class StockSessions extends StatefulWidget {
  const StockSessions({super.key, this.site, this.review = false});
  final String? site;
  final bool review;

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
        'id,warehouse_id,session_date,status,rejection_reason,opening_variance_reason,variance_reason,warehouse_locations(name)');
    query = query.eq('kind', 'stock');
    if (widget.review) {
      query = query.inFilter('status', [
        'pending_opening_approval',
        'pending_closing_approval',
      ]);
    } else {
      query = query.eq('warehouse_id', widget.site!);
    }
    return query.order('session_date', ascending: false).limit(50);
  }

  Future<void> _open([Map<String, dynamic>? session]) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => _StockSessionDetails(
        site: widget.site ?? session!['warehouse_id'] as String,
        session: session,
        review: widget.review,
      ),
    ));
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
                icon: const Icon(Icons.refresh))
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
                        child:
                            const Text('Sessions indisponibles. Réessayer')));
              }
              final rows = snapshot.data!;
              final today = CashSessions.kinshasaDay(DateTime.now());
              final canOpen = !widget.review &&
                  !rows.any((row) =>
                      row['status'] != 'rejected' &&
                      (row['status'] != 'closed' ||
                          row['session_date'] == today));
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (canOpen)
                    FilledButton(
                        onPressed: () => _open(),
                        child: const Text('Ouvrir le stock')),
                  if (widget.review && rows.isEmpty)
                    const Text('Aucune demande de stock en attente.'),
                  for (final row in rows)
                    Card(
                        child: ListTile(
                      title: Text(_label(row['status'])),
                      subtitle: Text([
                        (row['warehouse_locations'] as Map?)?['name'],
                        row['session_date'],
                        row['rejection_reason'],
                      ].whereType<String>().join(' · ')),
                      onTap: widget.review ? () => _open(row) : null,
                      trailing: switch (row['status']) {
                        'open' => TextButton(
                            onPressed: () => _open(row),
                            child: const Text('Clôturer')),
                        'closed' => IconButton(
                            onPressed: _busy
                                ? null
                                : () => _export(row['id'] as String),
                            tooltip: 'Imprimer le PDF Z stock',
                            icon: const Icon(Icons.picture_as_pdf_outlined)),
                        _ => widget.review
                            ? const Icon(Icons.chevron_right)
                            : null,
                      },
                    )),
                ],
              );
            },
          ),
        ),
      );
}

class _StockSessionDetails extends StatefulWidget {
  const _StockSessionDetails(
      {required this.site, required this.session, required this.review});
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
  String? _error;
  bool _busy = false;

  Future<List<Map<String, dynamic>>> _load() async {
    if (widget.review) {
      return _db
          .from('daily_control_stock_lines')
          .select(
              'product_id,opening_theoretical,opening_quantity,closing_theoretical,closing_quantity,products(name,unit_of_measure)')
          .eq('session_id', _id);
    }
    final required = <String>{};
    if (!_opening) {
      final previous = await _db
          .from('daily_control_stock_lines')
          .select('product_id')
          .eq('session_id', _id);
      required.addAll(previous.map((row) => row['product_id'] as String));
    }
    final products = <Map<String, dynamic>>[];
    // Page by the stable stock row ID to cover warehouses above the API row limit.
    for (var offset = 0;; offset += 500) {
      final page = await _db
          .from('inventory_stock')
          .select('id,product_id,quantity,products(name,unit_of_measure)')
          .eq('warehouse_id', widget.site)
          .order('id')
          .range(offset, offset + 499);
      products.addAll(page.where((row) =>
          row['quantity'] != 0 || required.contains(row['product_id'])));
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
                    decoration:
                        const InputDecoration(labelText: 'Motif obligatoire'),
                    onChanged: (value) =>
                        refresh(() => rejection = value.trim()),
                  ),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: const Text('Annuler')),
                    FilledButton(
                        onPressed: rejection.isEmpty
                            ? null
                            : () => Navigator.pop(dialog, true),
                        child: const Text('Confirmer le rejet')),
                  ],
                )),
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
      (false, true) => 'submit_daily_control_opening',
      (false, false) => 'submit_daily_control_closing',
    };
    try {
      await _db.rpc(rpc, params: {
        'p_id': _id,
        if (widget.review) ...{
          'p_approve': approve,
          if (approve == false)
            (_opening ? 'p_rejection' : 'p_reason'): rejection,
        } else ...{
          if (_opening) ...{'p_kind': 'stock', 'p_site': widget.site},
          'p_counts': _counts,
          'p_reason': _reason,
        },
      });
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
            title: Text(_opening ? 'Ouverture du stock' : 'Clôture du stock')),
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
                  items.any((row) =>
                      _counts.containsKey(row['product_id']) &&
                      _counts[row['product_id']] != row['quantity']);
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (items.isEmpty) const Text('Aucun produit à compter.'),
                  for (final row in items) _product(row),
                  if (!widget.review)
                    DropdownButtonFormField<String>(
                      initialValue: _reason,
                      decoration:
                          const InputDecoration(labelText: 'Motif de l’écart'),
                      items: const [
                        DropdownMenuItem(value: 'casse', child: Text('Casse')),
                        DropdownMenuItem(
                            value: 'erreur_saisie',
                            child: Text('Erreur de saisie')),
                        DropdownMenuItem(value: 'vol', child: Text('Vol')),
                        DropdownMenuItem(value: 'autre', child: Text('Autre')),
                      ],
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _reason = value),
                    ),
                  if (_error != null)
                    Text(_error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  const SizedBox(height: 16),
                  if (widget.review)
                    Wrap(spacing: 12, children: [
                      OutlinedButton(
                          onPressed: _busy ? null : () => _act(approve: false),
                          child: const Text('Rejeter')),
                      FilledButton(
                          onPressed: _busy ? null : () => _act(approve: true),
                          child: const Text('Approuver')),
                    ])
                  else
                    FilledButton(
                      onPressed: _busy ||
                              _counts.length != items.length ||
                              variance && _reason == null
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
                LengthLimitingTextInputFormatter(10)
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
        ],
      ),
    );
  }
}

Future<Uint8List> buildStockZ(Map report) async {
  final session = report['session'] as Map;
  final id = session['id'] as String;
  final logo = await rootBundle.load('assets/images/loliexpress_emblem.png');
  final regular = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
  final bold = await rootBundle.load('assets/fonts/Inter-Bold.ttf');
  final lines = List<Map<String, dynamic>>.from(report['lines'] as List);
  final valuesVisible =
      lines.any((row) => row.containsKey('variance_value_cdf'));
  final doc = pdf.Document(
      theme: pdf.ThemeData.withFont(
    base: pdf.Font.ttf(regular),
    bold: pdf.Font.ttf(bold),
  ));
  doc.addPage(pdf.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    maxPages: 500,
    header: (_) => pdf.Row(
      mainAxisAlignment: pdf.MainAxisAlignment.spaceBetween,
      children: [
        pdf.Image(
            pdf.MemoryImage(logo.buffer
                .asUint8List(logo.offsetInBytes, logo.lengthInBytes)),
            height: 40),
        pdf.Column(children: [
          pdf.Text('LoliExpress · Rapport Z stock'),
          pdf.Text('${report['warehouse']} · ${session['session_date']}'),
          pdf.Text(id, style: const pdf.TextStyle(fontSize: 8)),
        ]),
        pdf.BarcodeWidget(
            barcode: pdf.Barcode.qrCode(), data: id, width: 48, height: 48),
      ],
    ),
    footer: (context) => pdf.Text(
        'Document généré par LoliExpress ERP · ${context.pageNumber}/${context.pagesCount}'),
    build: (_) => [
      pdf.SizedBox(height: 12),
      pdf.TableHelper.fromTextArray(
        headers: [
          'Produit',
          'Unité',
          'Ouverture',
          'Entrées',
          'Sorties',
          'Ajust.',
          'Théorique',
          'Compté',
          'Écart',
          if (valuesVisible) 'Écart CDF',
        ],
        data: [
          for (final row in lines)
            [
              for (final key in [
                'product_name',
                'unit',
                'opening_quantity',
                'stock_in',
                'stock_out',
                'adjustments',
                'closing_theoretical',
                'closing_quantity',
                'variance',
                if (valuesVisible) 'variance_value_cdf',
              ])
                row[key]?.toString() ?? '—'
            ],
        ],
      ),
    ],
  ));
  return doc.save();
}
