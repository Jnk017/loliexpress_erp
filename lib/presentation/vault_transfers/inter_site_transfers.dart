import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../widgets/cash_count_grid.dart';
import '../cash_sessions/cash_sessions.dart';
import 'vault_transfers.dart';

class InterSiteTransfers extends StatefulWidget {
  const InterSiteTransfers({super.key, this.receiptsOnly = false});

  final bool receiptsOnly;

  @override
  State<InterSiteTransfers> createState() => _InterSiteTransfersState();
}

class _InterSiteTransfersState extends State<InterSiteTransfers> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<
      ({
        bool create,
        bool review,
        bool receive,
        List<Map<String, dynamic>> rows
      })> _data = _load();
  bool _busy = false;

  Future<
      ({
        bool create,
        bool review,
        bool receive,
        List<Map<String, dynamic>> rows
      })> _load() async {
    final roles = await Future.wait(
      ['comptable', 'admin', 'manager', 'cashier'].map(VaultTransfers.hasRole),
    );
    final receiptIds = roles[3]
        ? Set<String>.from(
            await _db.rpc('list_cash_transfers_to_receive') as List)
        : const <String>{};
    if (!roles.contains(true) || (widget.receiptsOnly && receiptIds.isEmpty)) {
      return (
        create: false,
        review: false,
        receive: false,
        rows: <Map<String, dynamic>>[],
      );
    }
    var query = _db
        .from('daily_cash_transfers')
        .select(
          'id,initiated_by,source_site,destination_site,currency,amount,status,motive,desired_date,reason,created_at,'
          'requester:user_profiles!daily_cash_transfers_initiated_by_fkey(full_name),'
          'source_cash:cash_registers!daily_cash_transfers_source_id_fkey(name),'
          'destination_cash:cash_registers!daily_cash_transfers_destination_cash_id_fkey(name),'
          'source:warehouse_locations!daily_cash_transfers_source_site_fkey(name),'
          'destination:warehouse_locations!daily_cash_transfers_destination_site_fkey(name)',
        )
        .eq('kind', 'inter_sites');
    if (widget.receiptsOnly) query = query.inFilter('id', receiptIds.toList());
    final rows = await query.order('created_at', ascending: false).limit(100);
    for (final row in rows) {
      row['can_receive'] = receiptIds.contains(row['id']);
    }
    return (
      create: roles[0] && !widget.receiptsOnly,
      review: !widget.receiptsOnly && (roles[0] || roles[1] || roles[2]),
      receive: roles[3],
      rows: rows,
    );
  }

  void _reload() {
    setState(() {
      _data = _load();
    });
  }

  Future<void> _create() async {
    final submitted = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const _InterSiteRequest()));
    if (mounted && submitted == true) _reload();
  }

  Future<void> _decide(Map<String, dynamic> row, {bool? approve}) async {
    final receipt = approve == null;
    final amount = row['amount'] as num;
    var reason = '';
    num? received;
    final notes = <int, int>{};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, refresh) => AlertDialog(
          title: Text(
            receipt
                ? 'Confirmer la réception'
                : approve
                    ? 'Approuver le transfert'
                    : 'Rejeter le transfert',
          ),
          scrollable: true,
          content: SizedBox(
              width: 420,
              height: approve == false ? null : 420,
              child: SingleChildScrollView(
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Montant attendu · ${CashCountGrid.money(amount, row['currency'] as String)}',
                  ),
                  if (receipt || approve == true)
                    CashCountGrid(
                      currency: row['currency'] as String,
                      title: receipt
                          ? 'Billetage reçu'
                          : 'Billetage de la caisse source',
                      counts: notes,
                      onChanged: (denomination, quantity) => refresh(() {
                        notes[denomination] = quantity;
                        received = CashCountGrid.total(notes) / 100;
                      }),
                    ),
                  if (approve == false || receipt && received != amount)
                    TextField(
                      decoration: const InputDecoration(
                        labelText: 'Motif obligatoire',
                      ),
                      onChanged: (value) =>
                          refresh(() => reason = value.trim()),
                    ),
                ],
              ))),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: (receipt
                      ? received != null &&
                          (received == amount || reason.isNotEmpty)
                      : (approve ? received == amount : reason.isNotEmpty))
                  ? () => Navigator.pop(dialog, true)
                  : null,
              child: Text(
                receipt && received != null && received != amount
                    ? 'Signaler l’écart'
                    : 'Confirmer',
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _db.rpc(
        receipt
            ? 'receive_daily_cash_transfer_with_notes'
            : approve
                ? 'approve_inter_site_cash_transfer_with_notes'
                : 'review_daily_cash_transfer',
        params: {
          'p_id': row['id'],
          if (receipt || approve == true)
            'p_notes': CashCountGrid.payload(notes)
          else
            'p_approve': false,
          if (reason.isNotEmpty) 'p_reason': reason,
        },
      );
      if (mounted) _reload();
    } on PostgrestException catch (error) {
      if (mounted) {
        final message = switch (error.code) {
          '55000' || '42501' => error.message,
          '22023'
              when error.message ==
                  'Cash register unavailable or insufficient balance' =>
            'Le solde disponible de la caisse source est insuffisant ou la caisse est inactive.',
          _ =>
            'Décision non enregistrée. Actualisez le transfert et réessayez.',
        };
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Opération refusée ou indisponible. Vérifiez la session de caisse.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Transferts inter-sites'),
          actions: [
            IconButton(
              onPressed: _busy ? null : _reload,
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: FutureBuilder(
            future: _data,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('Transferts indisponibles.'));
              }
              final data = snapshot.data;
              if (data == null) {
                return const Center(child: CircularProgressIndicator());
              }
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (data.create)
                    FilledButton(
                      onPressed: _busy ? null : _create,
                      child: const Text('Demander un transfert'),
                    ),
                  if (data.rows.isEmpty)
                    const Text('Aucun transfert dans votre périmètre.'),
                  for (final row in data.rows)
                    Card(
                      child: ListTile(
                        title: Text(
                          CashCountGrid.money(
                            row['amount'] as num,
                            row['currency'] as String,
                          ),
                        ),
                        subtitle: Text(
                          [
                            switch (row['status']) {
                              'approved' => 'À réceptionner · fonds réservés',
                              'received' => 'Réception confirmée',
                              'disputed' => 'En litige · fonds réservés',
                              'rejected' => 'Rejeté',
                              _ => 'En attente d’approbation',
                            },
                            if (row['source_site'] != null &&
                                row['destination_site'] != null)
                              "${(row['source'] as Map?)?['name'] ?? row['source_site']} → "
                                  "${(row['destination'] as Map?)?['name'] ?? row['destination_site']}",
                            if ((row['source_cash'] as Map?)?['name']
                                case final String source)
                              'Caisse source · $source',
                            if ((row['destination_cash'] as Map?)?['name']
                                case final String destination)
                              'Caisse destinataire · $destination',
                            if ((row['requester'] as Map?)?['full_name']
                                case final String author)
                              'Demandeur · $author',
                            if (row['created_at'] case final String date)
                              'Soumis le ${DateTime.tryParse(date)?.toLocal().toString().substring(0, 16) ?? date}',
                            if (row['desired_date']
                                case final String desiredDate
                                when !(row['created_at']?.toString().startsWith(
                                          desiredDate,
                                        ) ??
                                    false))
                              'Date souhaitée · $desiredDate',
                            if (row['status'] == 'pending_approval' &&
                                row['initiated_by'] == _db.auth.currentUser?.id)
                              'Vous ne pouvez pas approuver votre propre demande.',
                            row['motive'],
                            row['reason'],
                          ].whereType<String>().join(' · '),
                        ),
                        trailing: data.review &&
                                row['status'] == 'pending_approval' &&
                                row['initiated_by'] != _db.auth.currentUser?.id
                            ? Wrap(
                                children: [
                                  IconButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _decide(row, approve: false),
                                    tooltip: 'Rejeter',
                                    icon: const Icon(Icons.close),
                                  ),
                                  IconButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _decide(row, approve: true),
                                    tooltip: 'Approuver',
                                    icon: const Icon(Icons.check),
                                  ),
                                ],
                              )
                            : data.receive &&
                                    row['can_receive'] == true &&
                                    row['status'] == 'approved'
                                ? TextButton(
                                    onPressed:
                                        _busy ? null : () => _decide(row),
                                    child: const Text('Réceptionner'),
                                  )
                                : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
}

num? _amount(String value) {
  final input = value.trim().replaceAll(',', '.');
  if (!RegExp(r'^\d{1,15}(\.\d{1,2})?$').hasMatch(input)) return null;
  return num.tryParse(input);
}

class _InterSiteRequest extends StatefulWidget {
  const _InterSiteRequest();

  @override
  State<_InterSiteRequest> createState() => _InterSiteRequestState();
}

class _InterSiteRequestState extends State<_InterSiteRequest> {
  final _id = newRequestId();
  final _motive = TextEditingController();
  final _value = TextEditingController();
  late final Future<List<Map<String, dynamic>>> _accounts = Supabase
      .instance.client
      .from('cash_registers')
      .select('id,name,currency,warehouse_id,warehouse_locations(name)')
      .eq('is_active', true)
      .isFilter('delivery_driver_id', null)
      .inFilter('currency', ['CDF', 'USD']).order('name');
  Map<String, dynamic>? _source;
  Map<String, dynamic>? _destination;
  late String _date = CashSessions.kinshasaDay(DateTime.now());
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _motive.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _chooseDate() async {
    final today = DateTime.parse(CashSessions.kinshasaDay(DateTime.now()));
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime.parse(_date),
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (mounted && date != null) {
      setState(() => _date = date.toIso8601String().substring(0, 10));
    }
  }

  Future<void> _submit() async {
    final amount = _amount(_value.text);
    if (_destination == null ||
        _source == null ||
        amount == null ||
        amount <= 0 ||
        _motive.text.trim().isEmpty) {
      setState(
        () => _error =
            'Sélectionnez les deux caisses et renseignez le montant et le motif.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.rpc(
        'submit_daily_cash_transfer',
        params: {
          'p_id': _id,
          'p_kind': 'inter_sites',
          'p_source': _source!['id'],
          'p_destination': _destination!['id'],
          'p_amount': amount,
          'p_motive': _motive.text.trim(),
          'p_desired_date': _date,
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Demande refusée ou indisponible.';
        });
      }
    }
  }

  Widget _picker(
    String label,
    List<Map<String, dynamic>> accounts,
    Map<String, dynamic>? selected,
    ValueChanged<Map<String, dynamic>?> changed, {
    Key? key,
  }) =>
      DropdownButtonFormField<Map<String, dynamic>>(
        key: key,
        initialValue: selected,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final row in accounts)
            DropdownMenuItem(
              value: row,
              child: Text(
                "${row['name']} · ${(row['warehouse_locations'] as Map?)?['name'] ?? row['warehouse_id']} · ${row['currency']}",
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _busy || accounts.isEmpty ? null : changed,
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Demander un transfert')),
        body: SafeArea(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _accounts,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('Caisses indisponibles.'));
              }
              final accounts = snapshot.data;
              if (accounts == null) {
                return const Center(child: CircularProgressIndicator());
              }
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _picker(
                    'Caisse source',
                    accounts,
                    _source,
                    (row) => setState(() {
                      _source = row;
                      _destination = null;
                    }),
                  ),
                  _picker(
                    'Caisse de destination',
                    [
                      for (final row in accounts)
                        if (_source != null &&
                            row['currency'] == _source!['currency'] &&
                            row['warehouse_id'] != _source!['warehouse_id'])
                          row,
                    ],
                    _destination,
                    (row) => setState(() => _destination = row),
                    key: ValueKey(_source?['id']),
                  ),
                  TextField(
                    controller: _value,
                    enabled: !_busy,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'Montant'),
                  ),
                  TextField(
                    controller: _motive,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: 'Motif'),
                  ),
                  ListTile(
                    title: const Text('Date souhaitée'),
                    subtitle: Text(_date),
                    onTap: _busy ? null : _chooseDate,
                  ),
                  if (_error != null) Text(_error!),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: const Text('Soumettre au Manager'),
                  ),
                ],
              );
            },
          ),
        ),
      );
}
