import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';

class InterSiteStockRequests extends StatefulWidget {
  const InterSiteStockRequests({super.key});

  @override
  State<InterSiteStockRequests> createState() => _InterSiteStockRequestsState();
}

class _InterSiteStockRequestsState extends State<InterSiteStockRequests> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<dynamic> _rows = _load();
  bool _busy = false;

  Future<dynamic> _load() => _db.rpc('list_inter_site_stock_requests');

  Future<void> _run(String rpc, Map<String, dynamic> params) async {
    setState(() => _busy = true);
    try {
      await _db.rpc(rpc, params: params);
      if (mounted) setState(() => _rows = _load());
    } on PostgrestException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.code == '42501'
              ? 'Action hors de votre périmètre.'
              : error.message),
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Action indisponible. Réessayez.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    final data = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => const _StockRequestForm()),
    );
    if (mounted && data != null) {
      await _run('request_inter_site_stock', data);
    }
  }

  Future<void> _decide(Map row, bool approve) async {
    final result = await showDialog<({int? quantity, String reason})>(
      context: context,
      builder: (_) => _StockDecisionDialog(
        title: approve ? 'Approuver cette demande ?' : 'Rejeter cette demande',
        needsReason: !approve,
      ),
    );
    if (!mounted || result == null) return;
    await _run('decide_inter_site_stock', {
      'p_id': row['id'],
      'p_approve': approve,
      'p_reason': result.reason,
    });
  }

  Future<void> _revise(Map row) async {
    final result = await showDialog<({int? quantity, String reason})>(
      context: context,
      builder: (_) => _StockDecisionDialog(
        title: 'Réviser la quantité demandée',
        expected: row['quantity'] as int,
        revising: true,
        needsReason: true,
      ),
    );
    if (!mounted || result == null) return;
    await _run('revise_inter_site_stock', {
      'p_id': row['id'],
      'p_quantity': result.quantity,
      'p_reason': result.reason,
    });
  }

  Future<void> _move(Map row, {required bool receive}) async {
    final approved = row['quantity'] as int;
    final result = await showDialog<({int? quantity, String reason})>(
      context: context,
      builder: (_) => _StockDecisionDialog(
        title: receive ? 'Confirmer la réception' : 'Confirmer l’expédition',
        expected: approved,
        allowsDiscrepancy: receive,
      ),
    );
    if (!mounted || result == null) return;
    await _run(receive ? 'receive_inter_site_stock' : 'ship_inter_site_stock', {
      'p_id': row['id'],
      'p_quantity': result.quantity,
      if (receive) 'p_reason': result.reason,
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Transferts inter-sites de stock'),
          actions: [
            IconButton(
              tooltip: 'Actualiser',
              onPressed: _busy ? null : () => setState(() => _rows = _load()),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: FutureBuilder<dynamic>(
            future: _rows,
            builder: (_, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('Demandes indisponibles.'));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final rows =
                  (snapshot.data as List).map((row) => row['request'] as Map);
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (rows.isEmpty)
                    const Text('Aucune demande de stock dans votre périmètre.'),
                  for (final row in rows)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                '${row['product']} · ${row['quantity']} ${row['unit'] ?? ''}',
                                style: Theme.of(context).textTheme.titleMedium),
                            Text('${row['source']} → ${row['destination']}'),
                            Text(
                                '${_status(row['status'])} · ${row['reason']}'),
                            if (row['missing_shipper'] == true)
                              const Text(
                                  'Aucun expéditeur habilité au site source. Affectez un Gérant ou un Magasinier.'),
                            if (row['decision_reason'] case final String reason)
                              Text('Décision · $reason'),
                            if (row['receipt_reason'] case final String reason)
                              Text('Réception · $reason'),
                            Wrap(
                              spacing: 8,
                              children: [
                                if (row['can_decide'] == true) ...[
                                  OutlinedButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _decide(row, false),
                                    child: const Text('Rejeter'),
                                  ),
                                  FilledButton(
                                    onPressed:
                                        _busy ? null : () => _decide(row, true),
                                    child: const Text('Approuver'),
                                  ),
                                ],
                                if (row['can_revise'] == true)
                                  OutlinedButton(
                                    onPressed:
                                        _busy ? null : () => _revise(row),
                                    child: const Text('Réviser la quantité'),
                                  ),
                                if (row['can_ship'] == true)
                                  FilledButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _move(row, receive: false),
                                    child: const Text('Expédier'),
                                  ),
                                if (row['can_receive'] == true)
                                  FilledButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _move(row, receive: true),
                                    child: const Text('Confirmer la réception'),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        floatingActionButton: FutureBuilder<dynamic>(
          future: _sites,
          builder: (_, snapshot) => snapshot.data is List &&
                  (snapshot.data as List)
                      .any((row) => row['is_destination'] == true)
              ? FloatingActionButton.extended(
                  onPressed: _busy ? null : _create,
                  icon: const Icon(Icons.add),
                  label: const Text('Demander du stock'),
                )
              : const SizedBox.shrink(),
        ),
      );

  late final Future<dynamic> _sites = _db.rpc('list_inter_site_stock_sites');

  String _status(Object? status) => switch (status) {
        'pending' => 'En attente de décision',
        'approved' => 'À expédier',
        'rejected' => 'Rejetée',
        'shipped' => 'À réceptionner',
        'received' => 'Réception confirmée',
        'disputed' => 'Écart à la réception',
        _ => 'Statut inconnu',
      };
}

class _StockRequestForm extends StatefulWidget {
  const _StockRequestForm();

  @override
  State<_StockRequestForm> createState() => _StockRequestFormState();
}

class _StockRequestFormState extends State<_StockRequestForm> {
  SupabaseClient get _db => Supabase.instance.client;
  late final Future<List<dynamic>> _data = Future.wait([
    _db.rpc('list_inter_site_stock_sites'),
    _db
        .from('products')
        .select('id,name,unit_of_measure')
        .eq('is_active', true)
        .order('name'),
  ]);
  String? _source;
  String? _destination;
  String? _product;
  int? _quantity;
  String _reason = '';

  DropdownButtonFormField<String> _picker(
    String label,
    Iterable<dynamic> rows,
    String? selected,
    ValueChanged<String?> changed,
  ) =>
      DropdownButtonFormField(
        key: ValueKey((label, selected)),
        initialValue: selected,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final row in rows)
            DropdownMenuItem(
              value: row['id'] as String,
              child:
                  Text(row['name'] as String, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: changed,
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Demander du stock')),
        body: SafeArea(
          child: FutureBuilder<List<dynamic>>(
            future: _data,
            builder: (_, snapshot) {
              if (snapshot.hasError) {
                return const Center(
                    child: Text('Catalogue ou sites indisponibles.'));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final sites = snapshot.data![0] as List;
              final products = snapshot.data![1] as List;
              final destination =
                  sites.where((row) => row['id'] == _destination).firstOrNull;
              final product =
                  products.where((row) => row['id'] == _product).firstOrNull;
              final valid = _destination != null &&
                  _source != null &&
                  _product != null &&
                  (_quantity ?? 0) > 0 &&
                  _reason.isNotEmpty;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _picker(
                      'Site destinataire',
                      sites.where((row) => row['is_destination'] == true),
                      _destination,
                      (value) => setState(() {
                            _destination = value;
                            _source = null;
                          })),
                  _picker(
                      'Site source',
                      sites.where((row) =>
                          destination != null &&
                          row['site_id'] != destination['site_id']),
                      _source,
                      (value) => setState(() => _source = value)),
                  _picker('Produit', products, _product,
                      (value) => setState(() => _product = value)),
                  TextField(
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                        labelText:
                            'Quantité · ${product?['unit_of_measure'] ?? 'unité de base'}'),
                    onChanged: (value) =>
                        setState(() => _quantity = int.tryParse(value.trim())),
                  ),
                  TextField(
                    maxLength: 500,
                    decoration: const InputDecoration(labelText: 'Motif'),
                    onChanged: (value) =>
                        setState(() => _reason = value.trim()),
                  ),
                  FilledButton(
                    onPressed: !valid
                        ? null
                        : () => Navigator.pop(context, {
                              'p_id': newRequestId(),
                              'p_product': _product,
                              'p_source': _source,
                              'p_destination': _destination,
                              'p_quantity': _quantity,
                              'p_reason': _reason,
                            }),
                    child: const Text('Soumettre la demande'),
                  ),
                ],
              );
            },
          ),
        ),
      );
}

class _StockDecisionDialog extends StatefulWidget {
  const _StockDecisionDialog({
    required this.title,
    this.needsReason = false,
    this.expected,
    this.allowsDiscrepancy = false,
    this.revising = false,
  });

  final String title;
  final bool needsReason;
  final int? expected;
  final bool allowsDiscrepancy;
  final bool revising;
  @override
  State<_StockDecisionDialog> createState() => _StockDecisionDialogState();
}

class _StockDecisionDialogState extends State<_StockDecisionDialog> {
  late int? _quantity = widget.expected;
  String _reason = '';

  @override
  Widget build(BuildContext context) {
    final mismatch = widget.expected != null && _quantity != widget.expected;
    final reasonRequired =
        widget.needsReason || (mismatch && widget.allowsDiscrepancy);
    final valid = (widget.expected == null ||
            (_quantity != null &&
                _quantity! >= 0 &&
                (!mismatch || widget.allowsDiscrepancy || widget.revising))) &&
        (!widget.revising || (mismatch && (_quantity ?? 0) > 0)) &&
        (!reasonRequired || _reason.isNotEmpty);
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.expected case final int count)
            Text('Quantité approuvée : $count'),
          if (widget.allowsDiscrepancy || widget.revising)
            TextFormField(
              initialValue: _quantity?.toString(),
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                  labelText:
                      widget.revising ? 'Nouvelle quantité' : 'Quantité reçue'),
              onChanged: (value) =>
                  setState(() => _quantity = int.tryParse(value.trim())),
            ),
          if (reasonRequired)
            TextField(
              maxLength: 500,
              decoration: const InputDecoration(labelText: 'Motif obligatoire'),
              onChanged: (value) => setState(() => _reason = value.trim()),
            ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler')),
        FilledButton(
          onPressed: valid
              ? () =>
                  Navigator.pop(context, (quantity: _quantity, reason: _reason))
              : null,
          child: const Text('Confirmer'),
        ),
      ],
    );
  }
}
