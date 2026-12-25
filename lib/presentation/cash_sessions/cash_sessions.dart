import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../services/daily_z_print_service.dart';
import '../../widgets/cash_count_grid.dart';
import '../vault_transfers/inter_site_transfers.dart';
import '../vault_transfers/vault_transfers.dart';
import '../cod_cash/cod_cash.dart';

class CashSessions extends StatefulWidget {
  const CashSessions({super.key, this.review = false, this.allSites = false});

  final bool review;
  final bool allSites;

  static Future<String?> assignedSite() async =>
      await Supabase.instance.client.rpc('assigned_warehouse') as String?;

  static String kinshasaDay(DateTime time) => time
      .toUtc()
      .add(const Duration(hours: 1))
      .toIso8601String()
      .substring(0, 10);

  static Future<bool> canOperate() async {
    try {
      return await isOpen();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isOpen() async {
    final site = await assignedSite();
    if (site == null) return false;
    return await Supabase.instance.client.rpc(
          'is_daily_cash_open',
          params: {'p_site': site},
        ) ==
        true;
  }

  @override
  State<CashSessions> createState() => _CashSessionsState();
}

class _CashSessionsState extends State<CashSessions> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<(String?, List<Map<String, dynamic>>)> _data = _load();
  bool _busy = false;

  Future<(String?, List<Map<String, dynamic>>)> _load() async {
    final site = widget.review || widget.allSites
        ? null
        : await CashSessions.assignedSite();
    if (!widget.review && !widget.allSites && site == null) {
      return (null, <Map<String, dynamic>>[]);
    }
    final details = widget.review
        ? ',daily_control_cash_lines(currency,opening_theoretical,opening_amount,opening_notes,theoretical_amount,closing_amount,closing_notes,cash_registers(name))'
        : ',daily_control_cash_lines(currency,cash_registers(name))';
    var query = _db.from('daily_control_sessions').select(
          'id,cash_register_id,warehouse_id,session_date,status,rejection_reason,opening_variance_reason,opening_responsible_id,opening_variance_comment,variance_reason,initiated_by,created_at,opened_at,closing_requested_at,warehouse_locations(name),cash_registers!daily_control_sessions_cash_register_id_fkey(name,currency),user_profiles!daily_control_sessions_initiated_by_fkey(full_name)$details',
        );
    query = query.eq('kind', 'cash');
    if (widget.review) {
      query = query.inFilter('status', [
        'pending_opening_approval',
        'pending_closing_approval',
      ]);
    } else if (!widget.allSites) {
      query = query.eq('warehouse_id', site!);
    }
    final rows = await query.order('session_date', ascending: false).limit(50);
    return (site, rows);
  }

  void _refresh() {
    setState(() {
      _data = _load();
    });
  }

  Future<void> _count(
    String site, [
    String? sessionId,
    bool individual = false,
  ]) async {
    setState(() => _busy = true);
    try {
      final rows = await _db.rpc(
        'list_site_cash_register_sessions',
        params: {'p_site': site},
      );
      final registers = List<Map<String, dynamic>>.from(rows as List);
      if (sessionId != null) {
        final lines = await _db
            .from('daily_control_cash_lines')
            .select('cash_register_id')
            .eq('session_id', sessionId);
        final expected = lines.map((line) => line['cash_register_id']).toSet();
        registers.removeWhere((register) => !expected.contains(register['id']));
        if (registers.length != expected.length) {
          throw StateError('Une caisse de cette session est indisponible.');
        }
      }
      if (sessionId == null) {
        registers.removeWhere((register) => register['session_status'] != null);
      }
      if (!mounted) return;
      if (registers.isEmpty) {
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(
              rows.isEmpty
                  ? 'Aucune caisse configurée pour ce site'
                  : 'Aucune caisse disponible à l’ouverture',
            ),
            content: Text(
              rows.isEmpty
                  ? 'Demandez à l’Admin de créer une caisse CDF ou USD dans Trésorerie et de la rattacher à votre site.'
                  : 'Consultez l’état des caisses dans l’historique des sessions.',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Compris'),
              ),
            ],
          ),
        );
        return;
      }
      final selected = sessionId != null
          ? null
          : await showModalBottomSheet<Map<String, dynamic>>(
              context: context,
              useSafeArea: true,
              builder: (sheet) => ListView(
                shrinkWrap: true,
                children: [
                  const ListTile(title: Text('Choisir une caisse du site')),
                  for (final row in registers)
                    ListTile(
                      leading: const Icon(Icons.point_of_sale_outlined),
                      title: Text(row['name'] as String),
                      subtitle: Text(row['currency'] as String),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(sheet, row),
                    ),
                ],
              ),
            );
      if (!mounted || (sessionId == null && selected == null)) return;
      final saved = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => _CashCount(
            site: site,
            sessionId: sessionId,
            registers: selected == null ? registers : [selected],
            individual: sessionId == null || individual,
          ),
        ),
      );
      if (mounted && saved == true) _refresh();
    } catch (_) {
      if (mounted) _message('Impossible de charger les caisses du site.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _review(Map<String, dynamic> session) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => _CashReview(session: session)),
    );
    if (mounted && changed == true) _refresh();
  }

  Future<void> _export(String id) async {
    setState(() => _busy = true);
    try {
      final data = await _db
          .rpc('get_daily_control_z', params: {'p_session': id}) as Map;
      final bytes = await buildDailyZ(data, cash: true);
      if (mounted) {
        await Printing.layoutPdf(
          name: 'Z-caisse-${(data['session'] as Map)['session_date']}.pdf',
          onLayout: (_) async => bytes,
        );
      }
    } catch (_) {
      if (mounted) _message('Impossible d’ouvrir le rapport Z caisse.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) => ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));

  String _status(String status) => switch (status) {
        'pending_opening_approval' => 'Ouverture à approuver',
        'pending_closing_approval' => 'Clôture à approuver',
        'open' => 'Ouverte',
        'closed' => 'Clôturée',
        'rejected' => 'Rejetée',
        _ => status,
      };

  Future<void> _reconcileDenominations(Map<String, dynamic> row) async {
    final register = row['cash_registers'] as Map;
    final counts = <int, int>{};
    final requestId = newRequestId();
    var verified = false;
    var submitting = false;
    String? error;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: Text('Rapprocher le billetage · ${register['name']}'),
          content: SizedBox(
              width: 420,
              height: 420,
              child: SingleChildScrollView(
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                      'Comptez les espèces disponibles. Les fonds en attente de réception sont exclus.'),
                  CashCountGrid(
                    currency: register['currency'] as String,
                    counts: counts,
                    title: 'Comptage physique',
                    enabled: !submitting,
                    onChanged: (note, quantity) => update(() {
                      counts[note] = quantity;
                      verified = false;
                    }),
                  ),
                  CheckboxListTile(
                    title: const Text(
                        'Comptage vérifié, coupures non saisies à zéro'),
                    value: verified,
                    onChanged: submitting
                        ? null
                        : (value) => update(() => verified = value == true),
                  ),
                  if (error != null)
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                ],
              ))),
          actions: [
            TextButton(
              onPressed: submitting ? null : () => Navigator.pop(dialog),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: submitting || !verified
                  ? null
                  : () async {
                      update(() {
                        submitting = true;
                        error = null;
                      });
                      try {
                        await _db.rpc('reconcile_cash_drawer_denominations',
                            params: {
                              'p_register': row['cash_register_id'],
                              'p_request': requestId,
                              'p_notes': CashCountGrid.payload(counts),
                            });
                        if (dialog.mounted) Navigator.pop(dialog);
                      } on PostgrestException catch (cause) {
                        if (dialog.mounted) {
                          update(() {
                            submitting = false;
                            error = cause.message;
                          });
                        }
                      } catch (_) {
                        if (dialog.mounted) {
                          update(() {
                            submitting = false;
                            error = 'Connexion indisponible. Réessayez.';
                          });
                        }
                      }
                    },
              child: const Text('Enregistrer le comptage'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(
              widget.review ? 'Approbations caisse' : 'Sessions de caisse'),
          actions: [
            IconButton(
              onPressed: _busy ? null : _refresh,
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: FutureBuilder<(String?, List<Map<String, dynamic>>)>(
            future: _data,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: _refresh,
                    child: Text(switch (snapshot.error) {
                      PostgrestException(code: '42501') =>
                        'Accès aux sessions refusé (42501). Vérifiez votre site et votre rôle. Réessayer',
                      PostgrestException(code: 'PGRST202' || '42883') =>
                        'Service de sessions absent. Signalez la version du serveur. Réessayer',
                      PostgrestException(:final code) =>
                        'Erreur du service de sessions (${code ?? 'inconnue'}). Réessayer',
                      _ =>
                        'Connexion interrompue. Vérifiez le réseau puis réessayez.',
                    }),
                  ),
                );
              }
              final (site, rows) = snapshot.data!;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (site == null && !widget.review && !widget.allSites)
                    const Text('Aucun site de caisse affecté.'),
                  if (!widget.review) ...[
                    for (final (label, icon, screen) in [
                      (
                        'Transferts inter-sites',
                        Icons.swap_horiz,
                        const InterSiteTransfers(),
                      ),
                      (
                        'Remises cash COD',
                        Icons.local_shipping_outlined,
                        const CodCash(mode: CodCashMode.cashier),
                      ),
                    ])
                      Card(
                        child: ListTile(
                          leading: Icon(icon),
                          title: Text(label),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(
                            context,
                          ).push<void>(
                              MaterialPageRoute(builder: (_) => screen)),
                        ),
                      ),
                    if (!widget.allSites)
                      for (final row in rows.where((row) =>
                          row['status'] == 'open' &&
                          row['session_date'] ==
                              CashSessions.kinshasaDay(DateTime.now()) &&
                          row['cash_register_id'] != null &&
                          row['cash_registers'] is Map))
                        Card(
                          child: ListTile(
                            leading: const Icon(Icons.payments_outlined),
                            title: const Text('Rapprocher le billetage'),
                            subtitle: Text(
                                '${row['cash_registers']['name']} · ${row['cash_registers']['currency']}'),
                            onTap: _busy
                                ? null
                                : () => _reconcileDenominations(row),
                          ),
                        ),
                    const VaultAccessButton(labeled: true),
                    if (!rows.any((row) => row['status'] == 'open') &&
                        site != null)
                      const ListTile(
                        leading: Icon(Icons.lock_outline),
                        title: Text('Aucune caisse ouverte dans vos sessions'),
                      ),
                  ],
                  if (site != null)
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _count(site),
                      icon: const Icon(Icons.lock_open_outlined),
                      label: const Text('Ouvrir la caisse'),
                    ),
                  if (rows.isEmpty && widget.review)
                    const Text('Aucune demande de caisse en attente.'),
                  if (!widget.review && rows.isNotEmpty)
                    Text(
                      'Historique des sessions',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  for (final row in rows)
                    Card(
                      child: ListTile(
                        title: Text(_status(row['status'] as String)),
                        isThreeLine: true,
                        subtitle: Text(
                          [
                            if ((row['cash_registers'] as Map?)?['name']
                                case final String name)
                              '$name · ${(row['cash_registers'] as Map?)?['currency'] ?? ''}'
                            else
                              for (final line
                                  in (row['daily_control_cash_lines']
                                              as List? ??
                                          const [])
                                      .whereType<Map>())
                                '${(line['cash_registers'] as Map?)?['name'] ?? 'Caisse'} · ${line['currency'] ?? ''}',
                            if ((row['warehouse_locations'] as Map?)?['name']
                                case final String siteName)
                              siteName,
                            if ((row['user_profiles'] as Map?)?['full_name']
                                case final String author)
                              'Demandeur · $author',
                            if (row['status'] == 'open' &&
                                row['opened_at'] is String)
                              'Ouverte depuis ${_formatCashDate(row['opened_at'] as String)}'
                            else if (row['status'] ==
                                    'pending_closing_approval' &&
                                row['closing_requested_at'] is String)
                              _formatCashDate(
                                  row['closing_requested_at'] as String)
                            else if (row['created_at'] is String)
                              _formatCashDate(row['created_at'] as String)
                            else
                              row['session_date'],
                            if (widget.review)
                              for (final line
                                  in (row['daily_control_cash_lines']
                                              as List? ??
                                          const [])
                                      .whereType<Map>())
                                _cashSummary(
                                  line,
                                  row['status'] == 'pending_opening_approval',
                                ),
                            if (row['status'] == 'open' &&
                                row['session_date'] is String &&
                                (row['session_date'] as String).compareTo(
                                      CashSessions.kinshasaDay(DateTime.now()),
                                    ) <
                                    0)
                              'Clôturez la session de la veille avant d’ouvrir cette caisse aujourd’hui.',
                            if (row['rejection_reason'] != null)
                              row['rejection_reason'],
                          ].whereType<String>().join('\n'),
                        ),
                        trailing: widget.review
                            ? const Icon(Icons.chevron_right)
                            : row['status'] == 'open' && site != null
                                ? TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _count(
                                              site,
                                              row['id'] as String,
                                              row['cash_register_id'] != null,
                                            ),
                                    child: const Text('Clôturer la caisse'),
                                  )
                                : row['status'] == 'closed'
                                    ? IconButton(
                                        tooltip: 'Imprimer le PDF Z caisse',
                                        icon: const Icon(
                                            Icons.picture_as_pdf_outlined),
                                        onPressed: _busy
                                            ? null
                                            : () =>
                                                _export(row['id'] as String),
                                      )
                                    : null,
                        onTap: widget.review ? () => _review(row) : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
}

class _CashCount extends StatefulWidget {
  const _CashCount({
    required this.site,
    required this.registers,
    required this.individual,
    this.sessionId,
  });
  final String site;
  final List<Map<String, dynamic>> registers;
  final String? sessionId;
  final bool individual;

  @override
  State<_CashCount> createState() => _CashCountState();
}

class _CashCountState extends State<_CashCount> {
  late final String _requestId = widget.sessionId ?? newRequestId();
  late final _counts = {
    for (final register in widget.registers)
      register['id'] as String: <int, int>{},
  };
  final _confirmed = <String>{};
  final _empty = <String>{};
  final _gridVersions = <String, int>{};

  List<int> _missingNotes(Map<String, dynamic> row) =>
      (CashCountGrid.denominations[row['currency']] ?? const <int>[])
          .where((note) => !_counts[row['id']]!.containsKey(note))
          .toList();

  bool _requiresNonzeroCount(Map<String, dynamic> row) =>
      _opening && (row['theoretical'] as num? ?? 0) > 0;

  bool _invalidEmptyCount(Map<String, dynamic> row) =>
      _requiresNonzeroCount(row) &&
      CashCountGrid.total(_counts[row['id']]!) == 0;
  final _comment = TextEditingController();
  String? _responsible;
  bool get _opening => widget.sessionId == null;
  bool get _hasDifference => widget.registers.any(
        (row) =>
            CashCountGrid.total(_counts[row['id']]!) !=
            ((row['theoretical'] as num? ?? 0) * 100).round(),
      );
  late final _responsibles = _siteCashResponsibles(widget.site);

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  String? _reason;
  String? _error;
  bool _busy = false;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final opening = widget.sessionId == null;
    try {
      await Supabase.instance.client.rpc(
        opening
            ? 'submit_cash_register_opening'
            : widget.individual
                ? 'submit_cash_register_closing'
                : 'submit_daily_control_closing',
        params: {
          'p_id': _requestId,
          if (opening) 'p_site': widget.site,
          'p_counts': _counts.map(
            (id, notes) => MapEntry(id, CashCountGrid.payload(notes)),
          ),
          if (opening || _hasDifference)
            'p_reason': _hasDifference ? _reason : null,
          if (opening || widget.individual && _hasDifference) ...{
            'p_responsible': _hasDifference ? _responsible : null,
            'p_comment': _hasDifference ? _comment.text.trim() : null,
          },
        },
      );
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = switch (error.code) {
            '42501' => 'Cette demande est hors de votre périmètre.',
            '23505' =>
              'Une session existe déjà. Revenez à la liste et actualisez.',
            '55000' => 'La session a changé. Revenez à la liste et actualisez.',
            '22023' => error.message,
            _ => 'Enregistrement impossible. Réessayez.',
          };
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Connexion interrompue. Réessayez pour confirmer l’envoi.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title =
        widget.sessionId == null ? 'Ouvrir la caisse' : 'Clôturer la caisse';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final row in widget.registers) ...[
              Text(
                row['name'] as String,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              CashCountGrid(
                key: ValueKey((row['id'], _gridVersions[row['id']])),
                title: row['name'] as String,
                currency: row['currency'] as String,
                counts: _counts[row['id']]!,
                enabled: !_busy && !_empty.contains(row['id']),
                referenceCounts: _referenceNotes(row['reference_notes']),
                onCleared: (note) => setState(() {
                  _counts[row['id']]!.remove(note);
                  _confirmed.remove(row['id']);
                }),
                onChanged: (note, count) => setState(() {
                  _counts[row['id']]![note] = count;
                  _confirmed.remove(row['id']);
                }),
              ),
              Text(
                'Théorique · ${CashCountGrid.money(row['theoretical'] as num? ?? 0, row['currency'] as String)}',
              ),
              Text(
                'Réel · ${CashCountGrid.money(CashCountGrid.total(_counts[row['id']]!) / 100, row['currency'] as String)}',
              ),
              Text(
                'Écart · ${CashCountGrid.money(CashCountGrid.total(_counts[row['id']]!) / 100 - (row['theoretical'] as num? ?? 0), row['currency'] as String)}',
              ),
              if (!_empty.contains(row['id']) && _missingNotes(row).isNotEmpty)
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                            final id = row['id'] as String;
                            for (final note in _missingNotes(row)) {
                              _counts[id]![note] = 0;
                            }
                            _gridVersions.update(
                              id,
                              (revision) => revision + 1,
                              ifAbsent: () => 1,
                            );
                            _confirmed.remove(id);
                          }),
                  child: Text(
                    'Confirmer les coupures restantes à zéro (${_missingNotes(row).length})',
                  ),
                ),
              CheckboxListTile(
                title: const Text('Caisse vide'),
                subtitle: _requiresNonzeroCount(row)
                    ? const Text(
                        'Une ouverture à zéro est interdite lorsque le solde théorique est positif.',
                      )
                    : null,
                value: _empty.contains(row['id']),
                onChanged: _busy ||
                        _requiresNonzeroCount(row) ||
                        CashCountGrid.total(_counts[row['id']]!) != 0
                    ? null
                    : (checked) => setState(() {
                          final id = row['id'] as String;
                          _confirmed.remove(id);
                          if (checked == true) {
                            _empty.add(id);
                          } else {
                            _empty.remove(id);
                          }
                        }),
              ),
              CheckboxListTile(
                title: const Text('Comptage vérifié'),
                subtitle: const Text(
                  'Cochez après avoir renseigné ou confirmé toutes les coupures.',
                ),
                value: _confirmed.contains(row['id']),
                onChanged: _busy ||
                        !_empty.contains(row['id']) &&
                            _missingNotes(row).isNotEmpty
                    ? null
                    : (checked) => setState(() {
                          final id = row['id'] as String;
                          if (checked == true) {
                            _confirmed.add(id);
                          } else {
                            _confirmed.remove(id);
                          }
                        }),
              ),
              const Divider(),
            ],
            if (_hasDifference && _confirmed.length == _counts.length) ...[
              _cashMotive(_reason, (value) => setState(() => _reason = value)),
              if (_opening || widget.individual) ...[
                _responsibleField(
                  _responsibles,
                  _responsible,
                  (value) => setState(() => _responsible = value),
                ),
                TextField(
                  controller: _comment,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: 'Explications de l’écart',
                    counterText: '',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: !_busy &&
                      _confirmed.length == _counts.length &&
                      !widget.registers.any(_invalidEmptyCount) &&
                      (!_hasDifference ||
                          (_reason != null &&
                              (!_opening && !widget.individual ||
                                  (_responsible != null &&
                                      _comment.text.trim().isNotEmpty))))
                  ? _submit
                  : null,
              child: Text(_busy ? 'Envoi…' : 'Soumettre au Comptable'),
            ),
          ],
        ),
      ),
    );
  }
}

String _formatCashDate(String raw) =>
    DateTime.tryParse(raw)?.toLocal().toString().substring(0, 16) ?? raw;

String? _cashSummary(Map row, bool opening) {
  final expected = row[opening ? 'opening_theoretical' : 'theoretical_amount'];
  final actual = row[opening ? 'opening_amount' : 'closing_amount'];
  if (expected is! num || actual is! num) return null;
  final currency = row['currency'] as String;
  final name = (row['cash_registers'] as Map?)?['name'] ?? 'Caisse';
  return '$name · Théorique ${CashCountGrid.money(expected, currency)} · '
      'Réel ${CashCountGrid.money(actual, currency)} · '
      'Écart ${CashCountGrid.money(actual - expected, currency)}\n'
      'Billetage · ${CashCountGrid.summary(row[opening ? 'opening_notes' : 'closing_notes'])}';
}

Map<int, int>? _referenceNotes(Object? input) {
  if (input is! List) return null;
  return {
    for (final row in input.whereType<Map>())
      ((row['denomination'] as num) * 100).round():
          (row['quantity'] as num).toInt(),
  };
}

Future<List<Map<String, dynamic>>> _siteCashResponsibles(String site) async =>
    List<Map<String, dynamic>>.from(
      await Supabase.instance.client.rpc(
        'list_cash_variance_responsibles',
        params: {'p_site': site},
      ) as List,
    );

Widget _responsibleField(
  Future<List<Map<String, dynamic>>> people,
  String? selected,
  ValueChanged<String?> onChanged,
) =>
    FutureBuilder<List<Map<String, dynamic>>>(
      future: people,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Text('Utilisateurs du site indisponibles.');
        }
        if (!snapshot.hasData) return const LinearProgressIndicator();
        return DropdownButtonFormField<String>(
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Responsable du site'),
          initialValue: selected,
          items: [
            for (final person in snapshot.data!)
              DropdownMenuItem(
                value: person['id'] as String,
                child: Text(person['full_name'] as String),
              ),
          ],
          onChanged: onChanged,
        );
      },
    );

Widget _cashMotive(String? selected, ValueChanged<String?> onChanged) =>
    DropdownButtonFormField<String>(
      decoration: const InputDecoration(labelText: 'Motif de l’écart'),
      initialValue: selected,
      items: const [
        DropdownMenuItem(value: 'casse', child: Text('Casse')),
        DropdownMenuItem(
          value: 'erreur_saisie',
          child: Text('Erreur de saisie'),
        ),
        DropdownMenuItem(value: 'vol', child: Text('Vol')),
        DropdownMenuItem(value: 'autre', child: Text('Autre')),
      ],
      onChanged: onChanged,
    );

class _CashReview extends StatefulWidget {
  const _CashReview({required this.session});
  final Map<String, dynamic> session;

  @override
  State<_CashReview> createState() => _CashReviewState();
}

class _CashReviewState extends State<_CashReview> {
  late final _lines = Supabase.instance.client
      .from('daily_control_cash_lines')
      .select(
        'currency,opening_amount,opening_theoretical,opening_notes,theoretical_amount,closing_amount,closing_notes,variance,cash_registers(name)',
      )
      .eq('session_id', widget.session['id'] as String);
  bool _busy = false;
  bool get _opening => widget.session['status'] == 'pending_opening_approval';

  Future<void> _decide(bool approve, {bool difference = false}) async {
    String? motive = widget.session['opening_variance_reason'] as String?;
    String? responsible = widget.session['opening_responsible_id'] as String?;
    String comment =
        widget.session['opening_variance_comment'] as String? ?? '';
    final requiresDetails = approve &&
        _opening &&
        difference &&
        widget.session['cash_register_id'] != null;
    final people = requiresDetails
        ? _siteCashResponsibles(widget.session['warehouse_id'] as String)
        : null;
    String reason = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            approve ? 'Confirmer l’approbation ?' : 'Rejeter la demande',
          ),
          content: requiresDetails
              ? SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _cashMotive(
                        motive,
                        (value) => setDialogState(() => motive = value),
                      ),
                      _responsibleField(
                        people!,
                        responsible,
                        (value) => setDialogState(() => responsible = value),
                      ),
                      TextFormField(
                        initialValue: comment,
                        decoration: const InputDecoration(
                          labelText: 'Explications déclarées',
                        ),
                        readOnly: comment.isNotEmpty,
                        onChanged: (value) => comment = value,
                      ),
                    ],
                  ),
                )
              : approve
                  ? const Text('Les écarts déclarés seront comptabilisés.')
                  : TextField(
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Motif obligatoire',
                      ),
                      onChanged: (value) =>
                          setDialogState(() => reason = value.trim()),
                    ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: (approve &&
                          (!requiresDetails ||
                              motive != null && responsible != null)) ||
                      (!approve && reason.isNotEmpty)
                  ? () => Navigator.pop(dialog, true)
                  : null,
              child: const Text('Confirmer'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      await Supabase.instance.client.rpc(
        _opening
            ? 'review_cash_register_opening'
            : 'review_daily_control_closing',
        params: {
          'p_id': widget.session['id'],
          'p_approve': approve,
          if (!approve) (_opening ? 'p_rejection' : 'p_reason'): reason,
          if (requiresDetails) ...{
            'p_motive': motive,
            'p_responsible': responsible,
            'p_comment': comment,
          },
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Décision impossible. Vérifiez vos droits ou actualisez la file.',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title:
              Text(_opening ? 'Approuver l’ouverture' : 'Approuver la clôture'),
        ),
        body: SafeArea(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _lines,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('Billetage indisponible.'));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('Session du ${widget.session['session_date']}'),
                  Text(
                    'Site · ${(widget.session['warehouse_locations'] as Map?)?['name'] ?? 'Site de la session'}',
                  ),
                  if ((widget.session['user_profiles'] as Map?)?['full_name']
                      case final String author)
                    Text('Demandeur · $author'),
                  if (widget.session['created_at'] case final String date)
                    Text(
                      'Soumise le ${DateTime.tryParse(date)?.toLocal().toString().substring(0, 16) ?? date}',
                    ),
                  if (widget.session[_opening
                          ? 'opening_variance_reason'
                          : 'variance_reason']
                      case final String reason)
                    Text('Motif déclaré · $reason'),
                  for (final row in snapshot.data!)
                    if ((row[_opening
                            ? 'opening_theoretical'
                            : 'theoretical_amount'] as num?)
                        case final num expected)
                      if ((row[_opening ? 'opening_amount' : 'closing_amount']
                              as num?)
                          case final num actual)
                        ListTile(
                          title: Text(
                            '${(row['cash_registers'] as Map?)?['name'] ?? 'Caisse'} · ${row['currency']}',
                          ),
                          subtitle: Text(
                            'Théorique · ${CashCountGrid.money(expected, row['currency'] as String)}\n'
                            'Compté · ${CashCountGrid.money(actual, row['currency'] as String)}\n'
                            'Écart · ${CashCountGrid.money(actual - expected, row['currency'] as String)}\n'
                            'Billetage · ${CashCountGrid.summary(row[_opening ? 'opening_notes' : 'closing_notes'])}',
                          ),
                        ),
                  Wrap(
                    spacing: 12,
                    children: [
                      OutlinedButton(
                        onPressed: _busy ? null : () => _decide(false),
                        child: const Text('Rejeter'),
                      ),
                      FilledButton(
                        onPressed: _busy
                            ? null
                            : () => _decide(
                                  true,
                                  difference: snapshot.data!.any(
                                    (row) =>
                                        row['opening_theoretical'] !=
                                        row['opening_amount'],
                                  ),
                                ),
                        child: const Text('Approuver'),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      );
}
