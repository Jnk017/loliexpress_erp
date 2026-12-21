import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../widgets/cash_count_grid.dart';

enum CodCashMode { driver, accountant, cashier }

class CodCash extends StatefulWidget {
  const CodCash({super.key, required this.mode});

  final CodCashMode mode;

  @override
  State<CodCash> createState() => _CodCashState();
}

class _CodCashState extends State<CodCash> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<List<Map<String, dynamic>>> _sessions = _load();
  bool _busy = false;

  Future<List<Map<String, dynamic>>> _load() {
    var query = _db.from('cod_cash_sessions').select(
        'id,currency,session_date,status,warehouse_id,declared_amount,received_amount,dispute_reason,closing_rejection,declared_at,declared_notes,warehouse_locations(name),driver:user_profiles!cod_cash_sessions_driver_id_fkey(full_name)');
    if (widget.mode == CodCashMode.accountant) {
      query = query.inFilter(
          'status', ['pending_approval', 'awaiting_handoff', 'disputed']);
    } else if (widget.mode == CodCashMode.cashier) {
      query = query
          .inFilter('status', ['awaiting_handoff', 'disputed', 'handed_over']);
    }
    return query.order('session_date', ascending: false).limit(100);
  }

  void _reload() {
    setState(() {
      _sessions = _load();
    });
  }

  Future<void> _approve(Map<String, dynamic> row) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Approuver la déclaration COD ?'),
        content: Text(CashCountGrid.money(
            row['declared_amount'] as num, row['currency'] as String)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Approuver')),
        ],
      ),
    );
    if (!mounted || confirm != true || _busy) return;
    setState(() => _busy = true);
    try {
      await _db.rpc('approve_cod_cash_closing', params: {'p_id': row['id']});
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Approbation indisponible. Actualisez la file.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reject(Map<String, dynamic> row) async {
    var reason = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: const Text('Rejeter la clôture COD'),
          content: TextField(
            maxLength: 500,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Motif obligatoire'),
            onChanged: (value) => refresh(() => reason = value.trim()),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Annuler')),
            FilledButton(
                onPressed:
                    reason.isEmpty ? null : () => Navigator.pop(dialog, true),
                child: const Text('Rejeter')),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    setState(() => _busy = true);
    try {
      await _db.rpc('reject_cod_cash_closing',
          params: {'p_id': row['id'], 'p_reason': reason});
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Rejet indisponible. Actualisez la file.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _count(Map<String, dynamic> row) async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) =>
          _CodCount(row: row, receive: widget.mode == CodCashMode.cashier),
    ));
    if (mounted && saved == true) _reload();
  }

  String _label(Object? value) => switch (value) {
        'open' => 'Tournée ouverte',
        'pending_approval' => 'Déclaration à approuver',
        'awaiting_handoff' => 'À remettre au Caissier',
        'handed_over' => 'Remis au Caissier · clôturé',
        'disputed' => 'Remise en litige',
        _ => 'Statut indisponible',
      };

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(switch (widget.mode) {
              CodCashMode.driver => 'Ma caisse COD',
              CodCashMode.accountant => 'Approbations COD',
              CodCashMode.cashier => 'Remises cash COD',
            }),
            actions: [
              IconButton(
                  onPressed: _busy ? null : _reload,
                  tooltip: 'Actualiser',
                  icon: const Icon(Icons.refresh)),
            ]),
        body: SafeArea(
            child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _sessions,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Center(child: Text('Sessions COD indisponibles.'));
            }
            final rows = snapshot.data;
            if (rows == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return ListView(padding: const EdgeInsets.all(16), children: [
              if (rows.isEmpty)
                const Text('Aucune session COD dans votre périmètre.'),
              for (final row in rows)
                Card(
                    child: ListTile(
                  title: Text(_label(row['status'])),
                  subtitle: Text([
                    if ((row['driver'] as Map?)?['full_name']
                        case final String driver)
                      'Livreur · $driver',
                    if ((row['warehouse_locations'] as Map?)?['name']
                        case final String site)
                      'Site de remise · $site',
                    row['session_date'],
                    row['currency'],
                    if (row['declared_amount'] case final num amount)
                      'Déclaré : ${CashCountGrid.money(amount, row['currency'] as String)}',
                    if (row['received_amount'] case final num amount)
                      'Remis · ${CashCountGrid.money(amount, row['currency'] as String)}',
                    if (row['received_amount'] is num &&
                        row['declared_amount'] is num)
                      'Écart · ${CashCountGrid.money((row['received_amount'] as num) - (row['declared_amount'] as num), row['currency'] as String)}',
                    if (row['declared_notes'] != null)
                      'Billetage · ${CashCountGrid.summary(row['declared_notes'])}',
                    if (row['closing_rejection'] case final String reason
                        when row['status'] == 'open')
                      'Clôture à reprendre · $reason',
                    row['dispute_reason'],
                  ].whereType<String>().join('\n')),
                  trailing: switch ((widget.mode, row['status'])) {
                    (CodCashMode.driver, 'open') => TextButton(
                        onPressed: () => _count(row),
                        child: const Text('Déclarer')),
                    (CodCashMode.cashier, 'awaiting_handoff') => TextButton(
                        onPressed: () => _count(row),
                        child: const Text('Recevoir')),
                    (CodCashMode.accountant, 'pending_approval') => Wrap(
                        children: [
                          IconButton(
                              tooltip: 'Rejeter',
                              onPressed: _busy ? null : () => _reject(row),
                              icon: const Icon(Icons.close)),
                          IconButton(
                              tooltip: 'Approuver',
                              onPressed: _busy ? null : () => _approve(row),
                              icon: const Icon(Icons.check)),
                        ],
                      ),
                    _ => null,
                  },
                )),
            ]);
          },
        )),
      );
}

class _CodCount extends StatefulWidget {
  const _CodCount({required this.row, required this.receive});
  final Map<String, dynamic> row;
  final bool receive;

  @override
  State<_CodCount> createState() => _CodCountState();
}

class _CodCountState extends State<_CodCount> {
  SupabaseClient get _db => Supabase.instance.client;
  final _counts = <int, int>{};
  final _reason = TextEditingController();
  late final _registers = _loadRegisters();
  String? _register;
  String? _error;
  bool _confirmed = false;
  bool _busy = false;

  Future<List<Map<String, dynamic>>> _loadRegisters() async {
    if (!widget.receive) return [];
    final rows = await _db.rpc('list_operational_site_cash',
        params: {'p_site': widget.row['warehouse_id']});
    return List<Map<String, dynamic>>.from(rows as List)
        .where((row) => row['currency'] == widget.row['currency'])
        .toList();
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = CashCountGrid.total(_counts) / 100;
    final reason = _reason.text.trim();
    if (widget.receive &&
        amount != widget.row['declared_amount'] &&
        reason.isEmpty) {
      setState(() => _error = 'Ajoutez un motif pour signaler l’écart.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _db.rpc(
          widget.receive ? 'receive_cod_cash' : 'submit_cod_cash_closing',
          params: {
            'p_id': widget.row['id'],
            'p_notes': CashCountGrid.payload(_counts),
            if (widget.receive) 'p_destination': _register,
            if (widget.receive && reason.isNotEmpty) 'p_dispute': reason,
          });
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.code == '22023'
              ? error.message
              : 'Remise indisponible. Vérifiez le site, l’approbation et la session de caisse.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Connexion interrompue. Actualisez avant de réessayer.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final currency = widget.row['currency'] as String;
    return Scaffold(
      appBar: AppBar(
          title: Text(widget.receive
              ? 'Recevoir le cash COD'
              : 'Déclarer la fin de tournée')),
      body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
        if (!widget.receive)
          const Text(
              'La tournée sera clôturée après confirmation de la remise par le Caissier.'),
        if (widget.receive) ...[
          Text(
              'Montant déclaré · ${CashCountGrid.money(widget.row['declared_amount'] as num, currency)}'),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _registers,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text('Caisses indisponibles.');
              }
              final rows = snapshot.data;
              if (rows == null) return const LinearProgressIndicator();
              if (rows.isEmpty) {
                return const Text('Aucune caisse de réception disponible.');
              }
              return DropdownButtonFormField<String>(
                decoration:
                    const InputDecoration(labelText: 'Caisse de réception'),
                items: [
                  for (final row in rows)
                    DropdownMenuItem(
                        value: row['id'] as String,
                        child: Text(row['name'] as String))
                ],
                onChanged:
                    _busy ? null : (value) => setState(() => _register = value),
              );
            },
          ),
          TextField(
              controller: _reason,
              enabled: !_busy,
              decoration: const InputDecoration(
                  labelText: 'Motif du litige, le cas échéant')),
        ],
        CashCountGrid(
            currency: currency,
            counts: _counts,
            enabled: !_busy,
            title: 'Comptage physique',
            onChanged: (note, count) => setState(() {
                  _counts[note] = count;
                  _confirmed = false;
                })),
        CheckboxListTile(
            title: const Text('Comptage vérifié'),
            value: _confirmed,
            onChanged: _busy
                ? null
                : (value) => setState(() => _confirmed = value == true)),
        if (_error != null) Text(_error!),
        FilledButton(
            onPressed:
                _busy || !_confirmed || widget.receive && _register == null
                    ? null
                    : _submit,
            child: Text(widget.receive
                ? 'Enregistrer la remise ou le litige'
                : 'Soumettre au Comptable')),
      ])),
    );
  }
}
