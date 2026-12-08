import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/personnel_service.dart';
import '../../services/role_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/screen_state_view.dart';
import 'personnel_payment_dialog.dart';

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

  bool get _admin => RoleService.instance.currentRole == UserRole.admin;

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

  Future<void> _add({required bool employee}) async {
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
                  if (_admin)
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
                        trailing: _activeMenu(employee, 'employee'),
                      ),
                    ),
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
