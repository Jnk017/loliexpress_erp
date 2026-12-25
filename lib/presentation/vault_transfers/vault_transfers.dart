import 'package:flutter/material.dart';
import '../../widgets/workspace_action_card.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../widgets/cash_count_grid.dart';
import '../cash_sessions/cash_sessions.dart';
import 'inter_site_transfers.dart';

class VaultTransfers extends StatefulWidget {
  const VaultTransfers({super.key});

  static Future<bool> hasRole(String role) async {
    try {
      return await Supabase.instance.client.rpc(
            'daily_control_has_role',
            params: {
              'p_roles': [role],
            },
          ) ==
          true;
    } catch (_) {
      return false;
    }
  }

  @override
  State<VaultTransfers> createState() => _VaultTransfersState();
}

class _VaultTransfersState extends State<VaultTransfers> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<Set<String>> _roles = _loadRoles();
  int _queueRevision = 0;

  Future<Set<String>> _loadRoles() async {
    const names = ['site_manager', 'comptable', 'manager', 'admin', 'cashier'];
    final allowed = await Future.wait(names.map(VaultTransfers.hasRole));
    return {
      for (var i = 0; i < names.length; i++)
        if (allowed[i]) names[i],
    };
  }

  Future<void> _createCentralVault() async {
    var label = '';
    final name = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, update) => AlertDialog(
          title: const Text('Créer le coffre central'),
          content: TextField(
            autofocus: true,
            maxLength: 100,
            decoration: const InputDecoration(
              labelText: 'Libellé du coffre',
              helperText: 'Coffre central · CDF et USD',
            ),
            onChanged: (value) => update(() => label = value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed:
                  label.isEmpty ? null : () => Navigator.pop(dialog, label),
              child: const Text('Créer'),
            ),
          ],
        ),
      ),
    );
    if (name == null || !mounted) return;
    try {
      await _db.rpc('create_central_vault', params: {'p_name': name});
      if (!mounted) return;
      _refresh();
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Approvisionner le coffre central'),
          content: const Text(
            'Le coffre est ouvert à zéro en CDF et USD. Le Gérant ouvre Coffre et banque, '
            'choisit Transfert caisse → coffre depuis une caisse ouverte, puis saisit '
            'le billetage et le bordereau. Un autre responsable approuve le dépôt avant la première sortie.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Approvisionner plus tard'),
            ),
          ],
        ),
      );
    } on PostgrestException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.code == '23505'
                ? 'Un coffre central existe déjà.'
                : 'Création du coffre refusée ou indisponible.',
          ),
        ),
      );
    }
  }

  Future<void> _open(
    bool outgoing,
    Set<String> roles,
    String type,
    String label,
  ) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _VaultForm(
          outgoing: outgoing,
          roles: roles,
          type: type,
          label: label,
        ),
      ),
    );
    if (mounted) _refresh();
  }

  void _refresh() {
    setState(() {
      _roles = _loadRoles();
      _queueRevision++;
    });
  }

  Future<List<Map<String, dynamic>>> _pending(String table,
      {bool own = false}) async {
    final relations = table == 'daily_cash_transfers'
        ? 'drawer:cash_registers!daily_cash_transfers_source_id_fkey(name),site:warehouse_locations!daily_cash_transfers_source_site_fkey(name),bank:bank_accounts(account_name),requester:user_profiles!daily_cash_transfers_initiated_by_fkey(full_name)'
        : 'drawer:cash_registers(name),bank:bank_accounts(account_name),requester:user_profiles!central_vault_outflows_initiated_by_fkey(full_name)';
    var query =
        _db.from(table).select('*,$relations').eq('status', 'pending_approval');
    if (table == 'daily_cash_transfers') {
      query = query.inFilter('kind', ['coffre', 'banque']);
    }
    if (own) {
      final actor = _db.auth.currentUser?.id;
      if (actor == null) return [];
      query = query.eq('initiated_by', actor);
    }
    return query.order('created_at').limit(100);
  }

  Future<void> _review(Map<String, dynamic> row, bool out, bool approve) async {
    var reason = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text(
            approve ? 'Approuver le transfert ?' : 'Rejeter le transfert',
          ),
          content: approve
              ? Text(
                  CashCountGrid.money(
                    row['amount'] as num,
                    row['currency'] as String,
                  ),
                )
              : TextField(
                  decoration: const InputDecoration(
                    labelText: 'Motif obligatoire',
                  ),
                  onChanged: (value) => refresh(() => reason = value.trim()),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: approve || reason.isNotEmpty
                  ? () => Navigator.pop(dialog, true)
                  : null,
              child: const Text('Confirmer'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      await _db.rpc(
        out ? 'review_central_vault_outflow' : 'review_daily_cash_transfer',
        params: {
          'p_id': row['id'],
          'p_approve': approve,
          if (!approve) 'p_reason': reason,
        },
      );
      if (mounted) _refresh();
    } on PostgrestException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              switch (error.code) {
                '42501' => 'Validation hors de votre périmètre.',
                '55000' || '22023' => error.message,
                _ => 'Décision impossible. Actualisez la file.',
              },
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Connexion interrompue. Actualisez avant de réessayer.',
            ),
          ),
        );
      }
    }
  }

  Widget _queue(
      {required bool out, required Set<String> roles, bool own = false}) {
    return _VaultQueue(
      key: ValueKey((out, own, _queueRevision)),
      outgoing: out,
      own: own,
      roles: roles,
      load: () => _pending(
          out ? 'central_vault_outflows' : 'daily_cash_transfers',
          own: own),
      review: (row, approve) => _review(row, out, approve),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Coffre et banque'),
          actions: [
            IconButton(
              onPressed: _refresh,
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: FutureBuilder<Set<String>>(
            future: _roles,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final roles = snapshot.data ?? {};
              final deposits = roles.contains('site_manager');
              final outgoing = !roles.contains('cashier') &&
                  roles.intersection(
                      {'admin', 'manager', 'comptable'}).isNotEmpty;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (roles.contains('admin'))
                    OutlinedButton.icon(
                      onPressed: _createCentralVault,
                      icon: const Icon(Icons.add),
                      label: const Text('Créer le coffre central'),
                    ),
                  if (!deposits && !outgoing)
                    const Text('Aucune opération de coffre autorisée.'),
                  if (deposits)
                    for (final (type, label) in const [
                      ('coffre', 'Transfert caisse → coffre'),
                      ('banque', 'Transfert caisse → banque'),
                    ])
                      FilledButton(
                        onPressed: () => _open(false, roles, type, label),
                        child: Text(label),
                      ),
                  if (outgoing)
                    for (final (type, label) in const [
                      ('caisse', 'Sortie coffre → caisse'),
                      ('banque', 'Sortie coffre → banque'),
                    ])
                      FilledButton(
                        onPressed: () => _open(true, roles, type, label),
                        child: Text(label),
                      ),
                  if (outgoing)
                    Card(
                      child: ListTile(
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const InterSiteTransfers(),
                          ),
                        ),
                        leading: const Icon(Icons.swap_horiz),
                        title: const Text('Transferts inter-sites'),
                        trailing: const Icon(Icons.chevron_right),
                      ),
                    ),
                  if (roles
                      .any(const {'comptable', 'manager', 'admin'}.contains))
                    _queue(out: false, roles: roles),
                  if (outgoing) _queue(out: true, roles: roles),
                  if (deposits) _queue(out: false, roles: roles, own: true),
                ],
              );
            },
          ),
        ),
      );
}

class _VaultQueue extends StatefulWidget {
  const _VaultQueue({
    super.key,
    required this.outgoing,
    required this.own,
    required this.roles,
    required this.load,
    required this.review,
  });
  final bool outgoing;
  final bool own;
  final Set<String> roles;
  final Future<List<Map<String, dynamic>>> Function() load;
  final Future<void> Function(Map<String, dynamic>, bool) review;

  @override
  State<_VaultQueue> createState() => _VaultQueueState();
}

class _VaultQueueState extends State<_VaultQueue> {
  late final _rows = widget.load();
  bool _busy = false;

  bool _canDecide(Map<String, dynamic> row) {
    if (widget.own) return false;
    if (row['initiated_by'] == Supabase.instance.client.auth.currentUser?.id) {
      return false;
    }
    if (!widget.outgoing) return true;
    return widget.roles.contains('admin') ||
        row['approval_requires_admin'] != true &&
            widget.roles.contains('manager');
  }

  Future<void> _decide(Map<String, dynamic> row, bool approve) async {
    setState(() => _busy = true);
    try {
      await widget.review(row, approve);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(
    BuildContext context,
  ) =>
      FutureBuilder<List<Map<String, dynamic>>>(
        future: _rows,
        builder: (context, snapshot) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 16),
            Text(
              widget.own
                  ? 'Mes demandes en attente d’approbation'
                  : widget.outgoing
                      ? 'Sorties en attente'
                      : 'Dépôts à approuver',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (snapshot.hasError)
              const Text('File indisponible. Actualisez.')
            else if (!snapshot.hasData)
              const LinearProgressIndicator()
            else if (snapshot.data!.isEmpty)
              const Text('Aucune demande en attente.')
            else
              for (final row in snapshot.data!)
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
                        if ((row['site'] as Map?)?['name']
                            case final String site)
                          'Site · $site',
                        if (widget.outgoing)
                          'Du coffre central'
                        else
                          'De ${(row['drawer'] as Map?)?['name'] ?? 'la caisse du site'}',
                        if (widget.outgoing)
                          'Vers ${(row['drawer'] as Map?)?['name'] ?? (row['bank'] as Map?)?['account_name'] ?? row['destination_type']}'
                        else
                          'Vers ${(row['bank'] as Map?)?['account_name'] ?? row['kind']}',
                        if (row['deposit_reference']
                            case final String reference)
                          'Bordereau · $reference',
                        'Billetage · ${CashCountGrid.summary(row['cash_notes'])}',
                        if ((row['requester'] as Map?)?['full_name']
                            case final String name)
                          'Demandeur · $name',
                        if (row['created_at'] case final String date)
                          'Soumis le ${DateTime.tryParse(date)?.toLocal().toString().substring(0, 16) ?? date}',
                        row['motive'],
                        if (row['approval_requires_admin'] == true)
                          'Validation Super Admin requise · auto-approbation interdite',
                      ].whereType<String>().join('\n'),
                    ),
                    trailing: _canDecide(row)
                        ? Wrap(
                            children: [
                              IconButton(
                                onPressed:
                                    _busy ? null : () => _decide(row, false),
                                tooltip: 'Rejeter',
                                icon: const Icon(Icons.close),
                              ),
                              IconButton(
                                onPressed:
                                    _busy ? null : () => _decide(row, true),
                                tooltip: 'Approuver',
                                icon: const Icon(Icons.check),
                              ),
                            ],
                          )
                        : null,
                  ),
                ),
          ],
        ),
      );
}

class _VaultForm extends StatefulWidget {
  const _VaultForm({
    required this.outgoing,
    required this.roles,
    required this.type,
    required this.label,
  });
  final String type;
  final String label;
  final bool outgoing;
  final Set<String> roles;

  @override
  State<_VaultForm> createState() => _VaultFormState();
}

class _VaultFormState extends State<_VaultForm> {
  SupabaseClient get _db => Supabase.instance.client;
  final _notes = <int, int>{};
  final _reference = TextEditingController();
  final _motive = TextEditingController();
  final _id = newRequestId();
  late String _date = CashSessions.kinshasaDay(DateTime.now());
  String _currency = 'CDF';
  String? _source;
  num? _availableBalance;
  num? _accountingBalance;
  num? _reservedBalance;
  Map<int, int>? _availableNotes;
  Map<String, dynamic>? _destination;
  late Future<List<Map<String, dynamic>>> _sources = _loadSources();
  late Future<List<Map<String, dynamic>>> _destinations = _loadDestinations();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _reference.dispose();
    _motive.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _loadSources() async {
    if (widget.outgoing) return [];
    final currency = _currency;
    final site = await CashSessions.assignedSite();
    if (site == null) return [];
    final rows = await _db.rpc(
      'list_deposit_source_cash',
      params: {'p_site': site},
    );
    return List<Map<String, dynamic>>.from(
      rows as List,
    ).where((row) => row['currency'] == currency).toList();
  }

  Future<List<Map<String, dynamic>>> _loadDestinations() async {
    final data = await _db.rpc(
      widget.outgoing
          ? 'list_central_vault_outflow_destinations'
          : 'list_cash_deposit_destinations',
      params: {'p_currency': _currency},
    );
    return List<Map<String, dynamic>>.from(
      data as List,
    ).where((row) => row['destination_type'] == widget.type).toList();
  }

  Future<void> _submit() async {
    final row = _destination;
    if (_busy || row == null) return;
    final type = row['destination_type'] ?? row['kind'];
    final amount = CashCountGrid.total(_notes) / 100;
    final reference = _reference.text.trim();
    final motive = _motive.text.trim();
    if (amount <= 0 ||
        (!widget.outgoing &&
            (_source == null ||
                _availableBalance == null ||
                amount > _availableBalance!)) ||
        ((!widget.outgoing || type == 'banque') && reference.isEmpty) ||
        (widget.outgoing && type == 'caisse' && motive.isEmpty)) {
      setState(
        () => _error =
            'Vérifiez la caisse, le billetage, le bordereau et le motif requis.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final payload = CashCountGrid.payload(_notes);
      if (widget.outgoing) {
        await _db.rpc(
          'submit_central_vault_outflow',
          params: {
            'p_id': _id,
            'p_type': type,
            'p_destination': row['id'],
            'p_currency': _currency,
            'p_amount': amount,
            'p_notes': payload,
            'p_date': _date,
            'p_motive': motive,
            'p_deposit_reference': reference,
          },
        );
      } else {
        await _db.rpc(
          'submit_daily_cash_transfer',
          params: {
            'p_id': _id,
            'p_kind': type,
            'p_source': _source,
            'p_destination': row['id'],
            'p_amount': amount,
            'p_cash_notes': payload,
            'p_motive': motive,
            'p_deposit_reference': reference,
          },
        );
      }
      if (mounted) Navigator.pop(context);
    } on PostgrestException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = ['22023', '55000'].contains(error.code)
              ? error.message
              : 'Transfert refusé ou indisponible.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Connexion indisponible. Réessayez.';
        });
      }
    }
  }

  Future<void> _pickDate() async {
    final today = DateTime.parse(CashSessions.kinshasaDay(DateTime.now()));
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime.parse(_date),
      firstDate: DateTime(2000),
      lastDate: today,
    );
    if (mounted && date != null) {
      setState(() => _date = date.toIso8601String().substring(0, 10));
    }
  }

  @override
  Widget build(BuildContext context) {
    final dual = widget.roles.containsAll({'comptable', 'manager'});
    final type = _destination?['destination_type'] ?? _destination?['kind'];
    final amount = CashCountGrid.total(_notes) / 100;
    final needsReference = !widget.outgoing || type == 'banque';
    final needsMotive = widget.outgoing && type == 'caisse';
    final canSubmit = !_busy &&
        (widget.outgoing || _availableNotes != null) &&
        _destination != null &&
        amount > 0 &&
        (widget.outgoing ||
            (_availableBalance != null && amount <= _availableBalance!)) &&
        (!needsReference || _reference.text.trim().isNotEmpty) &&
        (!needsMotive || _motive.text.trim().isNotEmpty);
    return Scaffold(
      appBar: AppBar(title: Text(widget.label)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (widget.outgoing && dual)
              const Text(
                'La validation d’un Super Admin est obligatoire pour ce compte.',
              ),
            DropdownButtonFormField<String>(
              initialValue: _currency,
              decoration: const InputDecoration(labelText: 'Devise'),
              items: const [
                DropdownMenuItem(value: 'CDF', child: Text('CDF')),
                DropdownMenuItem(value: 'USD', child: Text('USD')),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      if (value == null || _currency == value) return;
                      setState(() {
                        _currency = value;
                        _source = null;
                        _availableBalance = null;
                        _accountingBalance = null;
                        _reservedBalance = null;
                        _availableNotes = null;
                        _destination = null;
                        _notes.clear();
                        _sources = _loadSources();
                        _destinations = _loadDestinations();
                      });
                    },
            ),
            if (!widget.outgoing)
              _VaultPicker(
                key: ValueKey(('source', _currency)),
                title: 'Caisse source',
                rows: _sources,
                enabled: !_busy,
                onChanged: (row) => setState(() {
                  _source = row?['id'] as String?;
                  _availableBalance = row?['available_balance'] as num?;
                  _accountingBalance = row?['accounting_balance'] as num?;
                  _reservedBalance = row?['reserved_balance'] as num?;
                  final notes = row?['denominations'];
                  _availableNotes = notes is Map
                      ? notes.map((key, value) => MapEntry(
                          int.parse(key.toString()), (value as num).toInt()))
                      : null;
                  _notes.clear();
                }),
              ),
            if (!widget.outgoing)
              if (_availableBalance case final num balance)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Solde disponible · ${CashCountGrid.money(balance, _currency)}',
                  ),
                  subtitle: Text([
                    if (_accountingBalance case final num accounting)
                      'Solde comptable · ${CashCountGrid.money(accounting, _currency)}',
                    if (_reservedBalance case final num reserved)
                      'En attente de réception · ${CashCountGrid.money(reserved, _currency)}',
                    balance < CashCountGrid.total(_notes) / 100
                        ? 'Solde insuffisant : ${CashCountGrid.money(balance, _currency)} disponibles.'
                        : 'Reste après transfert · ${CashCountGrid.money(balance - CashCountGrid.total(_notes) / 100, _currency)}',
                  ].join('\n')),
                ),
            _VaultPicker(
              key: ValueKey(('dest', _currency)),
              title: 'Destination',
              emptyHint: widget.type == 'coffre'
                  ? 'Demandez au Super Admin de créer le coffre central dans Coffre et banque.'
                  : null,
              rows: _destinations,
              enabled: !_busy,
              onChanged: (row) => setState(() => _destination = row),
            ),
            if (widget.outgoing)
              ListTile(
                title: const Text('Date de l’opération'),
                subtitle: Text(_date),
                trailing: const Icon(Icons.calendar_month_outlined),
                onTap: _busy ? null : _pickDate,
              ),
            TextField(
              controller: _reference,
              onChanged: (_) => setState(() {}),
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Référence du bordereau',
              ),
            ),
            TextField(
              controller: _motive,
              onChanged: (_) => setState(() {}),
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Motif de l’opération',
              ),
            ),
            if (!widget.outgoing && _source != null && _availableNotes == null)
              const Text(
                  'Billetage à rapprocher. Demandez au Caissier de vérifier les coupures de cette caisse.'),
            CashCountGrid(
              key: ValueKey((_currency, _source)),
              availableCounts: widget.outgoing ? null : _availableNotes,
              title: 'Billetage du transfert',
              currency: _currency,
              counts: _notes,
              enabled: !_busy && (widget.outgoing || _availableNotes != null),
              onChanged: (note, count) => setState(() => _notes[note] = count),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            FilledButton(
              onPressed: canSubmit ? _submit : null,
              child: Text(_busy ? 'Envoi…' : 'Confirmer la demande'),
            ),
          ],
        ),
      ),
    );
  }
}

class _VaultPicker extends StatelessWidget {
  const _VaultPicker({
    super.key,
    required this.title,
    this.emptyHint,
    required this.rows,
    required this.enabled,
    required this.onChanged,
  });
  final String title;
  final String? emptyHint;
  final Future<List<Map<String, dynamic>>> rows;
  final bool enabled;
  final ValueChanged<Map<String, dynamic>?> onChanged;

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<List<Map<String, dynamic>>>(
        future: rows,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          if (snapshot.hasError) return Text('$title indisponible.');
          final options = snapshot.data!;
          if (options.isEmpty) {
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.info_outline),
              title: Text('$title · aucun compte admissible'),
              subtitle: Text(
                emptyHint ??
                    'Vérifiez la devise et les comptes actifs dans Trésorerie.',
              ),
            );
          }
          return DropdownButtonFormField<Map<String, dynamic>>(
            decoration: InputDecoration(
              labelText: title,
              border: const OutlineInputBorder(),
            ),
            hint: Text('Choisir ${title.toLowerCase()}'),
            menuMaxHeight: 320,
            isExpanded: true,
            items: [
              for (final row in options)
                DropdownMenuItem(
                  value: row,
                  child: Text(
                    [
                      row['kind'] ?? row['destination_type'],
                      row['label'] ?? row['name'],
                    ].whereType<String>().join(' · '),
                  ),
                ),
            ],
            onChanged: enabled ? onChanged : null,
          );
        },
      );
}

class VaultAccessButton extends StatefulWidget {
  const VaultAccessButton({super.key, this.labeled = false});

  final bool labeled;

  @override
  State<VaultAccessButton> createState() => _VaultAccessButtonState();
}

class _VaultAccessButtonState extends State<VaultAccessButton> {
  late final _access = _canAccess();

  Future<bool> _canAccess() async {
    final roles = await Future.wait(
      [
        'site_manager',
        'comptable',
        'manager',
        'admin',
        'cashier',
      ].map(VaultTransfers.hasRole),
    );
    return roles[0] || !roles[4] && (roles[1] || roles[2] || roles[3]);
  }

  void _open() => Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => const VaultTransfers()));

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
        future: _access,
        builder: (context, snapshot) {
          if (snapshot.data != true) return const SizedBox.shrink();
          return widget.labeled
              ? WorkspaceActionCard(
                  onPressed: _open,
                  icon: const Icon(Icons.account_balance_outlined),
                  label: 'Transferts coffre et banque',
                )
              : IconButton(
                  tooltip: 'Coffre et banque',
                  icon: const Icon(Icons.account_balance_outlined),
                  onPressed: _open,
                );
        },
      );
}
