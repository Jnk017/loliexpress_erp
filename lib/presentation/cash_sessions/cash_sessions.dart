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
  const CashSessions({super.key, this.review = false});

  final bool review;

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
    final site = widget.review ? null : await CashSessions.assignedSite();
    if (!widget.review && site == null) return (null, <Map<String, dynamic>>[]);
    var query = _db.from('daily_control_sessions').select(
        'id,warehouse_id,session_date,status,rejection_reason,opening_variance_reason,variance_reason');
    query = query.eq('kind', 'cash');
    if (widget.review) {
      query = query.inFilter('status', [
        'pending_opening_approval',
        'pending_closing_approval',
      ]);
    } else {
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

  Future<void> _count(String site, [String? sessionId]) async {
    setState(() => _busy = true);
    try {
      final rows =
          await _db.rpc('list_operational_site_cash', params: {'p_site': site});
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
      if (!mounted) return;
      if (registers.isEmpty) {
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Aucune caisse configurée pour ce site'),
            content: const Text(
                'Demandez à l’Admin de créer une caisse CDF ou USD dans Trésorerie et de la rattacher à votre site. Actualisez ensuite les sessions.'),
            actions: [
              FilledButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('Compris')),
            ],
          ),
        );
        return;
      }
      final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => _CashCount(
          site: site,
          sessionId: sessionId,
          registers: registers,
        ),
      ));
      if (mounted && saved == true) _refresh();
    } catch (_) {
      if (mounted) _message('Impossible de charger les caisses du site.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _review(Map<String, dynamic> session) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => _CashReview(session: session),
    ));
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

  void _message(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  String _status(String status) => switch (status) {
        'pending_opening_approval' => 'Ouverture à approuver',
        'pending_closing_approval' => 'Clôture à approuver',
        'open' => 'Ouverte',
        'closed' => 'Clôturée',
        'rejected' => 'Rejetée',
        _ => status,
      };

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
                  child: const Text('Sessions indisponibles. Réessayer'),
                ));
              }
              final (site, rows) = snapshot.data!;
              final today = CashSessions.kinshasaDay(DateTime.now());
              final canOpen = site != null &&
                  !rows.any((row) =>
                      row['status'] != 'rejected' &&
                      (row['status'] != 'closed' ||
                          row['session_date'] == today));
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (site == null && !widget.review)
                    const Text('Aucun site de caisse affecté.'),
                  if (!widget.review)
                    OutlinedButton(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                            builder: (_) => const InterSiteTransfers()),
                      ),
                      child: const Text('Transferts inter-sites'),
                    ),
                  OutlinedButton(
                    onPressed: () =>
                        Navigator.of(context).push<void>(MaterialPageRoute(
                      builder: (_) => CodCash(
                          mode: widget.review
                              ? CodCashMode.accountant
                              : CodCashMode.cashier),
                    )),
                    child: Text(widget.review
                        ? 'Approbations COD'
                        : 'Remises cash COD'),
                  ),
                  const VaultAccessButton(labeled: true),
                  if (canOpen)
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _count(site),
                      icon: const Icon(Icons.lock_open_outlined),
                      label: const Text('Ouvrir la caisse'),
                    ),
                  if (rows.isEmpty && widget.review)
                    const Text('Aucune demande de caisse en attente.'),
                  for (final row in rows)
                    Card(
                      child: ListTile(
                        title: Text(_status(row['status'] as String)),
                        subtitle: Text([
                          row['session_date'],
                          if (row['rejection_reason'] != null)
                            row['rejection_reason'],
                        ].join(' · ')),
                        trailing: widget.review
                            ? const Icon(Icons.chevron_right)
                            : row['status'] == 'open' && site != null
                                ? TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () =>
                                            _count(site, row['id'] as String),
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
  const _CashCount(
      {required this.site, required this.registers, this.sessionId});
  final String site;
  final List<Map<String, dynamic>> registers;
  final String? sessionId;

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
            ? 'submit_daily_control_opening'
            : 'submit_daily_control_closing',
        params: {
          'p_id': _requestId,
          if (opening) ...{'p_kind': 'cash', 'p_site': widget.site},
          'p_counts': _counts
              .map((id, notes) => MapEntry(id, CashCountGrid.payload(notes))),
          'p_reason': _reason,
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
              Text(row['name'] as String,
                  style: Theme.of(context).textTheme.titleMedium),
              CashCountGrid(
                key: ValueKey(row['id']),
                title: row['name'] as String,
                currency: row['currency'] as String,
                counts: _counts[row['id']]!,
                enabled: !_busy,
                onChanged: (note, count) => setState(() {
                  _counts[row['id']]![note] = count;
                  _confirmed.remove(row['id']);
                }),
              ),
              CheckboxListTile(
                title: const Text(
                    'Comptage vérifié, y compris si la caisse est vide'),
                value: _confirmed.contains(row['id']),
                onChanged: _busy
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
            DropdownButtonFormField<String>(
              decoration:
                  const InputDecoration(labelText: 'Motif en cas d’écart'),
              initialValue: _reason,
              items: const [
                DropdownMenuItem(value: 'casse', child: Text('Casse')),
                DropdownMenuItem(
                    value: 'erreur_saisie', child: Text('Erreur de saisie')),
                DropdownMenuItem(value: 'vol', child: Text('Vol')),
                DropdownMenuItem(value: 'autre', child: Text('Autre')),
              ],
              onChanged:
                  _busy ? null : (value) => setState(() => _reason = value),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: !_busy && _confirmed.length == _counts.length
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
          'currency,opening_amount,opening_theoretical,theoretical_amount,closing_amount,variance')
      .eq('session_id', widget.session['id'] as String);
  bool _busy = false;
  bool get _opening => widget.session['status'] == 'pending_opening_approval';

  Future<void> _decide(bool approve) async {
    String reason = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
              approve ? 'Confirmer l’approbation ?' : 'Rejeter la demande'),
          content: approve
              ? const Text('Les écarts déclarés seront comptabilisés.')
              : TextField(
                  autofocus: true,
                  decoration:
                      const InputDecoration(labelText: 'Motif obligatoire'),
                  onChanged: (value) =>
                      setDialogState(() => reason = value.trim()),
                ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Annuler')),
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
    setState(() => _busy = true);
    try {
      await Supabase.instance.client.rpc(
        _opening
            ? 'review_daily_control_opening'
            : 'review_daily_control_closing',
        params: {
          'p_id': widget.session['id'],
          'p_approve': approve,
          if (!approve) (_opening ? 'p_rejection' : 'p_reason'): reason,
        },
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Décision impossible. Vérifiez vos droits ou actualisez la file.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(
                _opening ? 'Approuver l’ouverture' : 'Approuver la clôture')),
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
                  Text('Site · ${widget.session['warehouse_id']}'),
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
                              'Compté · ${CashCountGrid.money(actual, row['currency'] as String)}'),
                          subtitle: Text(
                              'Théorique · ${CashCountGrid.money(expected, row['currency'] as String)}\n'
                              'Écart · ${CashCountGrid.money(actual - expected, row['currency'] as String)}'),
                        ),
                  Wrap(spacing: 12, children: [
                    OutlinedButton(
                        onPressed: _busy ? null : () => _decide(false),
                        child: const Text('Rejeter')),
                    FilledButton(
                        onPressed: _busy ? null : () => _decide(true),
                        child: const Text('Approuver')),
                  ]),
                ],
              );
            },
          ),
        ),
      );
}
