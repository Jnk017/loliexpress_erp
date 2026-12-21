import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> openForexReview(BuildContext context, {bool readOnly = false}) =>
    Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => ForexReview(readOnly: readOnly)));

class ForexReview extends StatefulWidget {
  const ForexReview({super.key, this.readOnly = false});

  final bool readOnly;

  @override
  State<ForexReview> createState() => _ForexReviewState();
}

class _ForexReviewState extends State<ForexReview> {
  final _client = Supabase.instance.client;
  final _money = NumberFormat.decimalPattern('fr');
  late var _pending = _load();
  bool _reviewing = false;

  Future<List<Map<String, dynamic>>> _load() => _client
      .from('forex_cash_requests')
      .select(
          'id,warehouse_id,buy_usd,rate,usd_amount,cdf_amount,requested_at,received_notes,given_notes,warehouse_locations(name),requester:user_profiles!forex_cash_requests_requested_by_fkey(full_name)')
      .isFilter('executed_at', null)
      .isFilter('rejected_at', null)
      .order('requested_at', ascending: true)
      .limit(100);

  String _requestDetails(Map<String, dynamic> row) {
    final site = (row['warehouse_locations'] as Map?)?['name'];
    final author = (row['requester'] as Map?)?['full_name'];
    final requestedAt =
        DateTime.tryParse(row['requested_at']?.toString() ?? '')?.toLocal();
    return [
      if (site is String) '\nSite · $site',
      if (author is String) '\nDemandeur · $author',
      if (requestedAt != null)
        '\nSoumise le ${requestedAt.toString().substring(0, 16)}',
    ].join();
  }

  void _refresh() {
    final pending = _load();
    setState(() {
      _pending = pending;
    });
  }

  Future<void> _review(Map<String, dynamic> request) async {
    setState(() => _reviewing = true);
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ForexDecision(request: request),
    );
    if (!mounted) return;
    setState(() => _reviewing = false);
    if (result == null) return;
    _refresh();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result
          ? 'Demande approuvée et caisses mises à jour.'
          : 'Demande rejetée. Aucun mouvement de caisse.'),
    ));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Demandes de change'), actions: [
          IconButton(
            onPressed: _reviewing ? null : _refresh,
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh),
          ),
        ]),
        body: SafeArea(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _pending,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: _refresh,
                    child: const Text('Demandes indisponibles. Réessayer'),
                  ),
                );
              }
              final rows = snapshot.data!;
              if (rows.isEmpty) {
                return const Center(child: Text('Aucune demande en attente.'));
              }
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final row in rows)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.currency_exchange),
                        title: Text(row['buy_usd'] == true
                            ? 'Achat de dollars'
                            : 'Vente de dollars'),
                        subtitle:
                            Text('${_money.format(row['usd_amount'])} USD · '
                                '${_money.format(row['cdf_amount'])} CDF\n'
                                'Taux · ${_money.format(row['rate'])} CDF/USD'
                                '${_requestDetails(row)}'),
                        trailing: widget.readOnly ? null : const Icon(Icons.chevron_right),
                        onTap: widget.readOnly || _reviewing
                            ? null
                            : () => _review(row),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
}

class _ForexDecision extends StatefulWidget {
  const _ForexDecision({required this.request});

  final Map<String, dynamic> request;

  @override
  State<_ForexDecision> createState() => _ForexDecisionState();
}

class _ForexDecisionState extends State<_ForexDecision> {
  final _client = Supabase.instance.client;
  final _reason = TextEditingController();
  late final _accounts = _loadAccounts();
  Map<String, dynamic>? _usd;
  String? _cdf;
  bool _busy = false;
  bool _rejecting = false;
  String? _error;

  Future<List<Map<String, dynamic>>> _loadAccounts() async {
    var query = _client
        .from('cash_registers')
        .select(
            'id,name,currency,warehouse_id,current_balance,warehouse_locations(name)')
        .eq('is_active', true)
        .isFilter('delivery_driver_id', null)
        .inFilter('currency', ['USD', 'CDF']).not('warehouse_id', 'is', null);
    final site = widget.request['warehouse_id'];
    if (site != null) query = query.eq('warehouse_id', site);
    return query.order('name');
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_rejecting) {
        await _client.rpc('reject_forex_cash_request', params: {
          'p_id': widget.request['id'],
          'p_reason': _reason.text.trim(),
        });
      } else {
        await _client.rpc('approve_forex_cash_request', params: {
          'p_id': widget.request['id'],
          'p_usd_register': _usd!['id'],
          'p_cdf_register': _cdf,
        });
      }
      if (mounted) Navigator.of(context).pop(!_rejecting);
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (error.message) {
          'Le coût moyen USD de la caisse doit être rapproché' =>
            'Rapprochez le coût moyen USD de la caisse avant l’approbation.',
          'Solde USD insuffisant' ||
          'Cash register unavailable or insufficient balance' =>
            'Le solde de la caisse est insuffisant ou la caisse est indisponible.',
          'Cette demande a déjà été rejetée' ||
          'Cette opération a déjà été exécutée' =>
            'Cette demande a déjà été traitée. Actualisez la liste.',
          _ when error.code == '55000' => error.message,
          _ when error.code == '42501' =>
            'Vous ne pouvez pas traiter cette demande.',
          _ => 'Décision non enregistrée. Vérifiez les caisses et réessayez.',
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Décision non confirmée. Vous pouvez réessayer.';
      });
    }
  }

  String _notes(String key) {
    final notes = widget.request[key] as List;
    return notes
        .map((row) => "${row['quantity']} × ${row['denomination']}")
        .join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final buy = widget.request['buy_usd'] == true;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(_rejecting ? 'Rejeter la demande' : 'Valider le change'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Reçu ${buy ? 'USD' : 'CDF'} · ${_notes('received_notes')}'),
            Text('Remis ${buy ? 'CDF' : 'USD'} · ${_notes('given_notes')}'),
            const SizedBox(height: 12),
            if (_rejecting)
              TextField(
                controller: _reason,
                onChanged: (_) => setState(() {}),
                enabled: !_busy,
                maxLength: 500,
                decoration: const InputDecoration(
                    labelText: 'Motif du rejet', counterText: ''),
              )
            else
              FutureBuilder<List<Map<String, dynamic>>>(
                future: _accounts,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const LinearProgressIndicator();
                  }
                  if (snapshot.hasError) {
                    return const Text(
                        'Caisses indisponibles. Rouvrez la demande pour réessayer.');
                  }
                  final rows = snapshot.data!;
                  final usd =
                      rows.where((account) => account['currency'] == 'USD');
                  final cdf = rows.where((account) =>
                      account['currency'] == 'CDF' &&
                      account['warehouse_id'] == _usd?['warehouse_id']);
                  if (usd.isEmpty ||
                      !rows.any((account) => account['currency'] == 'CDF')) {
                    return const Text(
                        'Une caisse USD et une caisse CDF actives sont requises.');
                  }
                  return Column(children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(buy
                          ? 'Caisse de contrepartie · USD'
                          : 'Caisse source · USD'),
                    ),
                    DropdownButton<Map<String, dynamic>>(
                      itemHeight: null,
                      isExpanded: true,
                      value: _usd,
                      hint: const Text('Caisse USD'),
                      items: [
                        for (final account in usd)
                          DropdownMenuItem(
                              value: account,
                              child: Text(_accountLabel(account), maxLines: 2))
                      ],
                      onChanged: _busy
                          ? null
                          : (value) => setState(() {
                                _usd = value;
                                _cdf = null;
                              }),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(!buy
                          ? 'Caisse de contrepartie · CDF'
                          : 'Caisse source · CDF'),
                    ),
                    DropdownButton<String>(
                      itemHeight: null,
                      isExpanded: true,
                      value: _cdf,
                      hint: const Text('Caisse CDF du même site'),
                      items: [
                        for (final account in cdf)
                          DropdownMenuItem(
                              value: account['id'] as String,
                              child: Text(_accountLabel(account), maxLines: 2))
                      ],
                      onChanged: _busy || cdf.isEmpty
                          ? null
                          : (value) => setState(() => _cdf = value),
                    ),
                  ]);
                },
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Annuler'),
          ),
          if (!_rejecting)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _rejecting = true;
                        _error = null;
                      }),
              child: const Text('Rejeter'),
            ),
          FilledButton(
            onPressed: _busy ||
                    (_rejecting
                        ? _reason.text.trim().isEmpty
                        : _usd == null || _cdf == null)
                ? null
                : _submit,
            child: Text(_rejecting ? 'Confirmer le rejet' : 'Approuver'),
          ),
        ],
      ),
    );
  }

  String _accountLabel(Map<String, dynamic> account) {
    final site = (account['warehouse_locations'] as Map?)?['name'];
    final name = account['name'] as String;
    return site == null || site == name ? name : '$site · $name';
  }
}
