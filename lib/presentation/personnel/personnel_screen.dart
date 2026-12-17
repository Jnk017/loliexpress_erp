import '../../services/role_service.dart';
import '../../widgets/master_change_workflow.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/personnel_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/screen_state_view.dart';
import 'personnel_payment_dialog.dart';
import '../user_role_management/widgets/create_user_dialog.dart';

class PersonnelScreen extends StatefulWidget {
  const PersonnelScreen({super.key});

  @override
  State<PersonnelScreen> createState() => _PersonnelScreenState();
}

class _PersonnelScreenState extends State<PersonnelScreen> {
  final _service = PersonnelService();
  late Future<List<List<Map<String, dynamic>>>> _references;
  Future<List<Map<String, dynamic>>>? _history;
  String? _employeeId;
  int _offset = 0;
  bool _categoriesTab = false;

  bool get _admin => MasterChanges.reviewer;
  SupabaseClient get _client => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _references = Future.wait([_service.employees(), _service.categories()]);
  }

  void _reload() {
    setState(() {
      _references = Future.wait([_service.employees(), _service.categories()]);
      final id = _employeeId;
      if (id != null) _history = _service.history(id, _offset);
    });
  }

  void _select(String id) => setState(() {
        _employeeId = id;
        _offset = 0;
        _history = _service.history(id, 0);
      });

  Future<void> _mutate(Future<void> Function() action) async {
    try {
      await action();
      if (mounted) _reload();
    } catch (_) {
      if (mounted) {
        _showError(
            'L’enregistrement a échoué. Vérifiez si la référence existe déjà.');
      }
    }
  }

  void _showError(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _editEmployee(Map<String, dynamic> employee) async {
    final saved = await showMasterRecordEditor(context,
        entity: 'employee',
        title: 'Modifier l’employé',
        row: employee,
        fields: const {
          'full_name': 'Nom complet',
          'employee_code': 'Matricule',
          'job_title': 'Poste',
          'email': 'E-mail',
          'phone': 'Téléphone',
          'address': 'Adresse',
          'emergency_contact': 'Contact d’urgence',
          'contract_type': 'Contrat',
        }, updateRecord: (patch) async {
      final id = employee['id'] as String;
      final fixed = await _client
          .from('personnel_fixed_payments')
          .select('category_id,amount,currency')
          .eq('employee_id', id);
      const keys = [
        'full_name',
        'employee_code',
        'job_title',
        'email',
        'phone',
        'address',
        'emergency_contact',
        'contract_type',
        'warehouse_id',
        'hired_on'
      ];
      await _client.rpc('save_personnel_profile', params: {
        'p_id': id,
        'p_profile': {for (final key in keys) key: employee[key], ...patch},
        'p_fixed_payments': fixed,
      });
    });
    if (saved && mounted) _reload();
  }

  Future<void> _addEmployee() async {
    try {
      final sites = await _client
          .from('warehouse_locations')
          .select('id,name')
          .eq('is_active', true)
          .order('name');
      if (!mounted) return;
      var name = '', code = '';
      var provision = false;
      String? site;
      final values = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (context) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    title: const Text('Nouvel employé'),
                    scrollable: true,
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(
                          maxLength: 48,
                          decoration: const InputDecoration(
                              labelText: 'Matricule', counterText: ''),
                          onChanged: (value) =>
                              update(() => code = value.trim())),
                      TextField(
                          maxLength: 160,
                          decoration: const InputDecoration(
                              labelText: 'Nom complet', counterText: ''),
                          onChanged: (value) =>
                              update(() => name = value.trim())),
                      DropdownButtonFormField<String>(
                          initialValue: site,
                          isExpanded: true,
                          decoration:
                              const InputDecoration(labelText: 'Entrepôt'),
                          items: [
                            for (final row in sites)
                              DropdownMenuItem(
                                  value: row['id'] as String,
                                  child: Text(row['name'] as String))
                          ],
                          onChanged: (value) => update(() => site = value)),
                      if (_canManageAccounts)
                        SwitchListTile(
                          title: const Text('Créer un compte utilisateur ?'),
                          value: provision,
                          onChanged: (value) => update(() => provision = value),
                        ),
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Annuler')),
                      FilledButton(
                          onPressed:
                              site == null || name.isEmpty || code.isEmpty
                                  ? null
                                  : () => Navigator.pop(context, {
                                        'employee_code': code,
                                        'full_name': name,
                                        'warehouse_id': site,
                                      }),
                          child: const Text('Créer')),
                    ],
                  )));
      if (!mounted || values == null) return;
      await _mutate(() async {
        final id = await _client.rpc('save_personnel_profile', params: {
          'p_id': null,
          'p_profile': values,
          'p_fixed_payments': []
        });
        if (mounted && provision && id is String) {
          await _openAccountDialog({...values, 'id': id});
        }
      });
    } catch (_) {
      if (mounted) _showError('Chargement des entrepôts impossible.');
    }
  }

  bool get _canManageAccounts =>
      RoleService.instance.hasPermission('users.manage_roles');

  Future<void> _openAccountDialog(Map<String, dynamic> employee) async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => CreateUserDialog(employee: employee),
    );
    if (mounted && created == true) _reload();
  }

  Future<void> _linkExistingAccount(Map<String, dynamic> employee) async {
    var email = employee['email'] as String? ?? '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, update) => AlertDialog(
          title: const Text('Lier un compte existant'),
          content: TextFormField(
            initialValue: email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'E-mail du compte'),
            onChanged: (value) => update(() => email = value.trim()),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Annuler')),
            FilledButton(
              onPressed: email.contains('@')
                  ? () => Navigator.pop(dialog, email)
                  : null,
              child: const Text('Lier le compte'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    await _mutate(() async {
      await _client.rpc('link_personnel_account_by_email', params: {
        'p_employee_id': employee['id'],
        'p_email': chosen,
      });
    });
  }

  Future<void> _add({required bool employee}) async {
    if (employee) {
      await _addEmployee();
      return;
    }
    var name = '';
    var code = '';
    final form = GlobalKey<FormState>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(employee ? 'Nouvel employé' : 'Nouvelle catégorie'),
        content: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (employee) ...[
                  TextFormField(
                    decoration: const InputDecoration(
                        labelText: 'Matricule', counterText: ''),
                    maxLength: 48,
                    onChanged: (value) => code = value.trim(),
                    validator: (_) =>
                        code.isEmpty ? 'Indiquez un matricule.' : null,
                  ),
                  const SizedBox(height: AppTheme.spaceMedium),
                ],
                TextFormField(
                  decoration: InputDecoration(
                      labelText: employee ? 'Nom complet' : 'Intitulé',
                      counterText: ''),
                  maxLength: employee ? 160 : 80,
                  onChanged: (value) => name = value.trim(),
                  validator: (_) =>
                      name.isEmpty ? 'Ce champ est requis.' : null,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Annuler')),
          FilledButton(
            onPressed: () {
              if (form.currentState?.validate() == true) {
                Navigator.pop(dialogContext, true);
              }
            },
            child: const Text('Créer'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _mutate(() => employee
        ? _service.createEmployee(code, name)
        : _service.createCategory(name));
  }

  Future<void> _submit(Map<String, dynamic> employee,
      List<Map<String, dynamic>> categories) async {
    final submitted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PersonnelPaymentDialog(
        service: _service,
        employee: employee,
        categories: categories,
      ),
    );
    if (mounted && submitted == true) {
      _offset = 0;
      _reload();
    }
  }

  Future<void> _openProof(String path) async {
    try {
      final url = await _service.proofUrl(path);
      if (!await launchUrl(Uri.parse(url),
              mode: LaunchMode.externalApplication) &&
          mounted) {
        _showError('Le justificatif est indisponible.');
      }
    } catch (_) {
      if (mounted) _showError('Le justificatif est indisponible.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Personnel'),
        actions: [
          IconButton(
              onPressed: _reload,
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<List<List<Map<String, dynamic>>>>(
          future: _references,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (!snapshot.hasData) {
              return ScreenStateView.error(
                  message: 'Le registre RH est indisponible.',
                  onAction: _reload);
            }
            final employees = snapshot.data![0];
            final categories = snapshot.data![1];
            final employee =
                employees.where((row) => row['id'] == _employeeId).firstOrNull;
            final activeCategories =
                categories.where((row) => row['is_active'] == true).toList();
            return ListView(
              padding: const EdgeInsets.all(AppTheme.spaceLarge),
              children: [
                Wrap(
                  spacing: AppTheme.spaceSmall,
                  children: [
                    ChoiceChip(
                      label: const Text('Employés'),
                      selected: !_categoriesTab,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _categoriesTab = false),
                    ),
                    ChoiceChip(
                      label: const Text('Catégories'),
                      selected: _categoriesTab,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _categoriesTab = true),
                    ),
                  ],
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                if (_categoriesTab) ...[
                  if (RoleService.instance.hasPermission('categories.create'))
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton.icon(
                        onPressed: () => _add(employee: false),
                        icon: const Icon(Icons.add),
                        label: const Text('Nouvelle catégorie'),
                      ),
                    ),
                  for (final category in categories)
                    Card(
                      margin: const EdgeInsets.only(top: AppTheme.spaceSmall),
                      child: ListTile(
                        title: Text(category['label'] as String),
                        subtitle: Text(category['is_active'] == true
                            ? 'Active'
                            : 'Archivée'),
                        trailing: _activeMenu(category, 'category'),
                      ),
                    ),
                ] else ...[
                  if (_admin)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton.icon(
                        onPressed: () => _add(employee: true),
                        icon: const Icon(Icons.person_add_outlined),
                        label: const Text('Nouvel employé'),
                      ),
                    ),
                  if (employees.isEmpty)
                    const ScreenStateView(
                      icon: Icons.badge_outlined,
                      message: 'Aucun employé enregistré.',
                    )
                  else ...[
                    const SizedBox(height: AppTheme.spaceMedium),
                    DropdownButtonFormField<String>(
                      key: ValueKey(_employeeId),
                      initialValue: employee?['id'] as String?,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Employé'),
                      items: [
                        for (final row in employees)
                          DropdownMenuItem(
                            value: row['id'] as String,
                            child: Text(
                                "${row['full_name']} · ${row['employee_code']}",
                                overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (id) {
                        if (id != null) _select(id);
                      },
                    ),
                  ],
                  if (employee != null) ...[
                    const SizedBox(height: AppTheme.spaceLarge),
                    Card(
                      margin: EdgeInsets.zero,
                      child: ListTile(
                        title: Text(employee['full_name'] as String),
                        subtitle: Text(employee['is_active'] == true
                            ? 'Actif'
                            : 'Archivé'),
                        trailing:
                            Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                              onPressed: () => _editEmployee(employee),
                              icon: const Icon(Icons.edit_outlined),
                              tooltip: 'Modifier'),
                          if (_activeMenu(employee, 'employee')
                              case final menu?)
                            menu,
                        ]),
                      ),
                    ),
                    const SizedBox(height: AppTheme.spaceMedium),
                    Text(employee['user_id'] != null
                        ? 'Compte utilisateur lié'
                        : 'Aucun compte utilisateur lié'),
                    if (_canManageAccounts &&
                        employee['user_id'] == null &&
                        employee['is_active'] == true)
                      Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: () => _openAccountDialog(employee),
                            child: const Text('Créer un compte'),
                          ),
                          TextButton(
                            onPressed: () => _linkExistingAccount(employee),
                            child: const Text('Lier un compte existant'),
                          ),
                        ],
                      ),
                    MasterChangeBanner(
                        key: ObjectKey(employee),
                        entity: 'employee',
                        id: employee['id'] as String),
                    const SizedBox(height: AppTheme.spaceMedium),
                    if (employee['is_active'] == true &&
                        activeCategories.isNotEmpty)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OutlinedButton.icon(
                          onPressed: () => _submit(employee, activeCategories),
                          icon: const Icon(Icons.receipt_long_outlined),
                          label: const Text('Demander un paiement'),
                        ),
                      ),
                    const SizedBox(height: AppTheme.spaceLarge),
                    Text('Historique des paiements',
                        style: theme.textTheme.titleLarge),
                    _historyList(employee['id'] as String),
                  ],
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget? _activeMenu(Map<String, dynamic> row, String type) {
    if (!_admin) return null;
    final active = row['is_active'] == true;
    return PopupMenuButton<bool>(
      tooltip: 'Options',
      itemBuilder: (_) => [
        PopupMenuItem(
            value: !active, child: Text(active ? 'Archiver' : 'Réactiver'))
      ],
      onSelected: (value) =>
          _mutate(() => _service.setActive(type, row['id'] as String, value)),
    );
  }

  Widget _historyList(String employeeId) =>
      FutureBuilder<List<Map<String, dynamic>>>(
        future: _history,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (!snapshot.hasData) return const Text('Historique indisponible.');
          final rows = snapshot.data!;
          final number =
              NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: 2);
          final date = DateFormat('dd/MM/yyyy');
          return Column(
            children: [
              if (rows.isEmpty)
                const ListTile(title: Text('Aucun paiement sur cette page.')),
              for (final row in rows)
                Card(
                  margin: const EdgeInsets.only(top: AppTheme.spaceSmall),
                  child: ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: Text(
                        "${row['category']} · ${number.format(row['amount'])} ${row['currency']}"),
                    subtitle: Text(
                      "${_status(row['status'])} · Demande du ${date.format(DateTime.parse(row['recorded_at']).toLocal())}"
                      "${row['paid_at'] == null ? '' : ' · Payé le ${date.format(DateTime.parse(row['paid_at']).toLocal())}'}",
                    ),
                    trailing: IconButton(
                      tooltip: 'Ouvrir le justificatif',
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () => _openProof(row['proof_path'] as String),
                    ),
                  ),
                ),
              if (_offset > 0 || rows.length == 50)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: _offset > 0
                          ? () => _changePage(employeeId, -50)
                          : null,
                      child: const Text('Précédent'),
                    ),
                    TextButton(
                      onPressed: rows.length == 50
                          ? () => _changePage(employeeId, 50)
                          : null,
                      child: const Text('Suivant'),
                    ),
                  ],
                ),
            ],
          );
        },
      );

  void _changePage(String id, int delta) => setState(() {
        _offset += delta;
        _history = _service.history(id, _offset);
      });

  String _status(Object? status) => switch (status) {
        'pending_approval' => 'À approuver',
        'pending_payment' || 'approved' => 'À payer',
        'paid' || 'executed' => 'Payé',
        'rejected' => 'Refusé',
        _ => 'En cours',
      };
}
