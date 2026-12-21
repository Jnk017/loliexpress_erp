import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/role_service.dart';
import 'workspace_action_card.dart';

class MasterChanges {
  static SupabaseClient get _client => Supabase.instance.client;
  static bool get reviewer =>
      RoleService.instance.hasPermission('changes.review');
  static bool get canReview =>
      reviewer || RoleService.instance.hasPermission('changes.review.site');

  static Future<void> submit(
      String entity, String id, Map<String, dynamic> values) async {
    await _client.rpc('submit_master_record_change', params: {
      'p_entity': entity,
      'p_id': id,
      'p_patch': values,
    });
  }

  static String error(Object error) => switch (error) {
        PostgrestException(code: '23505') =>
          'Une demande est déjà en attente pour cette fiche.',
        PostgrestException(code: 'P0003') =>
          'Modifiez au moins un champ avant l’envoi.',
        PostgrestException(code: '40001') =>
          'La fiche a changé depuis la demande. Rejetez-la puis demandez une nouvelle modification.',
        _ => 'L’opération n’a pas pu être enregistrée.',
      };
}

class MasterChangeBanner extends StatefulWidget {
  const MasterChangeBanner({super.key, required this.entity, required this.id});
  final String entity, id;

  @override
  State<MasterChangeBanner> createState() => _MasterChangeBannerState();
}

class _MasterChangeBannerState extends State<MasterChangeBanner> {
  late Future<bool> _status = _load();
  Future<bool> _load() async =>
      await Supabase.instance.client.rpc('master_record_change_pending',
          params: {'p_entity': widget.entity, 'p_id': widget.id}) ==
      true;

  @override
  void didUpdateWidget(covariant MasterChangeBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.id != oldWidget.id || widget.entity != oldWidget.entity) {
      _status = _load();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
      future: _status,
      builder: (_, snapshot) => snapshot.data == true
          ? const Card(
              child: ListTile(
                  leading: Icon(Icons.hourglass_top_outlined),
                  title: Text(
                      'Une demande de modification est en attente de validation.')))
          : const SizedBox.shrink());
}

Future<bool> showMasterRecordEditor(
  BuildContext context, {
  required String entity,
  required String title,
  required Map<String, dynamic> row,
  required Map<String, String> fields,
  Future<void> Function(Map<String, dynamic>)? updateRecord,
}) async {
  final id = row['id'] as String;
  final direct = MasterChanges.reviewer && updateRecord != null;
  final values = <String, dynamic>{};
  final form = GlobalKey<FormState>();
  bool busy = false;
  String? error;
  return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => StatefulBuilder(
              builder: (context, update) => PopScope(
                  canPop: !busy,
                  child: AlertDialog(
                    title: Text(title),
                    scrollable: true,
                    content: Form(
                        key: form,
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          MasterChangeBanner(entity: entity, id: id),
                          for (final entry in fields.entries)
                            TextFormField(
                              initialValue: row[entry.key]?.toString(),
                              enabled: !busy,
                              maxLength: 500,
                              decoration: InputDecoration(
                                  labelText: entry.value, counterText: ''),
                              validator: (input) => const [
                                        'name',
                                        'company_name',
                                        'full_name',
                                        'sku',
                                        'employee_code'
                                      ].contains(entry.key) &&
                                      (input ?? '').trim().isEmpty
                                  ? 'Champ requis'
                                  : null,
                              onSaved: (input) {
                                final value = input?.trim() ?? '';
                                if (value !=
                                    (row[entry.key]?.toString() ?? '')) {
                                  values[entry.key] =
                                      value.isEmpty ? null : value;
                                }
                              },
                            ),
                          if (error != null) Text(error!),
                        ])),
                    actions: [
                      TextButton(
                          onPressed:
                              busy ? null : () => Navigator.pop(context, false),
                          child: const Text('Annuler')),
                      FilledButton(
                          onPressed: busy
                              ? null
                              : () async {
                                  if (!form.currentState!.validate()) return;
                                  values.clear();
                                  form.currentState!.save();
                                  if (values.isEmpty) {
                                    update(() =>
                                        error = 'Modifiez au moins un champ.');
                                    return;
                                  }
                                  update(() => busy = true);
                                  try {
                                    if (direct) {
                                      await updateRecord(values);
                                    } else {
                                      await MasterChanges.submit(
                                          entity, id, values);
                                    }
                                    if (context.mounted) {
                                      Navigator.pop(context, true);
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      update(() {
                                        busy = false;
                                        error = MasterChanges.error(e);
                                      });
                                    }
                                  }
                                },
                          child: Text(direct
                              ? 'Enregistrer'
                              : 'Demander la modification')),
                    ],
                  )))) ??
      false;
}

class MasterChangeReviewTile extends StatelessWidget {
  const MasterChangeReviewTile({super.key, this.workspace = false});

  final bool workspace;

  @override
  Widget build(BuildContext context) {
    if (!MasterChanges.canReview) return const SizedBox.shrink();
    void open() => Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const MasterChangeReviewPage()));
    if (workspace) {
      return WorkspaceActionCard(
        label: 'Demandes de modification',
        icon: const Icon(Icons.fact_check_outlined),
        accent: const Color(0xffa78442),
        onPressed: open,
      );
    }
    return Card(
        child: ListTile(
      leading: const Icon(Icons.fact_check_outlined),
      title: const Text('Demandes de modification'),
      trailing: const Icon(Icons.chevron_right),
      onTap: open,
    ));
  }
}

class MasterChangeReviewPage extends StatefulWidget {
  const MasterChangeReviewPage({super.key});

  @override
  State<MasterChangeReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<MasterChangeReviewPage> {
  final _client = Supabase.instance.client;
  late Future<dynamic> _requests = _client.rpc('list_master_record_changes');
  bool _busy = false;

  Future<void> _decide(String id, bool approve) async {
    var note = '';
    final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: Text(approve
                  ? 'Approuver la modification ?'
                  : 'Rejeter la demande ?'),
              content: approve
                  ? null
                  : TextField(
                      maxLength: 500,
                      decoration: const InputDecoration(
                          labelText: 'Motif (facultatif)', counterText: ''),
                      onChanged: (value) => note = value.trim()),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Annuler')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(approve ? 'Approuver' : 'Rejeter')),
              ],
            ));
    if (!mounted || accepted != true || _busy) return;
    setState(() => _busy = true);
    try {
      await _client.rpc('decide_master_record_change', params: {
        'p_id': id,
        'p_approve': approve,
        'p_note': note.isEmpty ? null : note,
      });
      if (mounted) {
        setState(() => _requests = _client.rpc('list_master_record_changes'));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(MasterChanges.error(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Demandes de modification')),
        body: FutureBuilder<dynamic>(
            future: _requests,
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Center(
                    child: OutlinedButton(
                        onPressed: () => setState(() => _requests =
                            _client.rpc('list_master_record_changes')),
                        child: const Text('Chargement impossible. Réessayer')));
              }
              final rows = snapshot.data as List;
              if (rows.isEmpty) {
                return const Center(child: Text('Aucune demande en attente.'));
              }
              return ListView(padding: const EdgeInsets.all(12), children: [
                for (final row in rows)
                  Card(
                      child: ExpansionTile(
                    title: Text(row['label'] as String),
                    subtitle: Text(row['requester'] as String? ??
                        'Demandeur indisponible'),
                    children: [
                      for (final entry in (row['patch'] as Map).entries)
                        ListTile(
                            title: Text(entry.key.toString()),
                            subtitle: Text(
                                'Actuel · ${row['before'][entry.key] ?? '—'}\nProposé · ${entry.value ?? '—'}')),
                      Padding(
                          padding: const EdgeInsets.all(10),
                          child: Wrap(spacing: 10, children: [
                            TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _decide(row['id'] as String, false),
                                child: const Text('Rejeter')),
                            FilledButton(
                                onPressed: _busy
                                    ? null
                                    : () => _decide(row['id'] as String, true),
                                child: const Text('Approuver')),
                          ])),
                    ],
                  )),
              ]);
            }),
      );
}
