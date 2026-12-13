import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/user_management_service.dart';
import '../../../theme/app_theme.dart';

class EditUserDialog extends StatefulWidget {
  const EditUserDialog({super.key, required this.user, this.service});

  final Map<String, dynamic> user;
  final UserManagementService? service;

  @override
  State<EditUserDialog> createState() => _EditUserDialogState();
}

class _EditUserDialogState extends State<EditUserDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _service = widget.service ?? UserManagementService();
  late final _name =
      TextEditingController(text: widget.user['full_name']?.toString() ?? '');
  late final _phone =
      TextEditingController(text: widget.user['phone']?.toString() ?? '');
  late final _company = TextEditingController(
      text: widget.user['company_name']?.toString() ?? '');
  late final _roles = assignedUserRoles(widget.user).toSet();

  List<Map<String, dynamic>> _catalog = [];
  List<Map<String, dynamic>> _warehouses = [];
  String? _warehouse;
  String? _error;
  bool _loading = true;
  bool _loadFailed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final options = await _service.getUserEditorOptions();
      if (!mounted) return;
      final site = widget.user['warehouse_id']?.toString();
      setState(() {
        _catalog = options.roles;
        _warehouses = options.warehouses;
        _warehouse = _warehouses.any((row) => row['id'] == site) ? site : null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  String? get _primaryRole {
    if (_roles.contains('admin')) return 'admin';
    final current = widget.user['role'];
    final legacy = _catalog.where(
        (role) => role['legacy_role'] != null && _roles.contains(role['code']));
    final previous =
        legacy.where((role) => role['legacy_role'] == current).firstOrNull;
    return (previous ?? legacy.firstOrNull)?['code'] as String?;
  }

  Future<void> _save() async {
    if (_formKey.currentState?.validate() != true) return;
    final id = widget.user['id']?.toString();
    final warehouse = _warehouse;
    if (id == null || warehouse == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _service.updateUser(
        userId: id,
        fullName: _name.text.trim(),
        phone: _phone.text.trim(),
        companyName: _company.text.trim(),
        primaryRole: _primaryRole,
        roles: _roles.toList()..sort(),
        warehouseId: warehouse,
      );
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = switch (error.code) {
          '42501' => 'Vous ne pouvez pas modifier cette attribution de rôles.',
          '22023' => 'Vérifiez les rôles sélectionnés et l’entrepôt actif.',
          _ => 'Impossible d’enregistrer les modifications. Réessayez.',
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Impossible d’enregistrer les modifications. Réessayez.';
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _company.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = !_loading && !_loadFailed && !_saving;
    return AlertDialog(
      title: const Text('Modifier l’utilisateur'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.user['email'] case final String email
                  when email.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppTheme.spaceMedium),
                  child: Text(email, style: theme.textTheme.bodyMedium),
                ),
              if (_loading) const LinearProgressIndicator(),
              if (_loadFailed) ...[
                const Text('Impossible de charger les rôles et les entrepôts.'),
                TextButton(
                    onPressed: _loadOptions, child: const Text('Réessayer')),
              ],
              if (!_loading && !_loadFailed) ...[
                TextFormField(
                  controller: _name,
                  enabled: active,
                  decoration: const InputDecoration(
                    labelText: 'Nom complet',
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Renseignez le nom complet.'
                      : null,
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                DropdownButtonFormField<String>(
                  initialValue: _warehouse,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Entrepôt de rattachement',
                    prefixIcon: Icon(Icons.warehouse_outlined),
                  ),
                  items: [
                    for (final row in _warehouses)
                      DropdownMenuItem(
                          value: row['id'] as String,
                          child: Text(row['name'].toString(),
                              overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: active ? (value) => _warehouse = value : null,
                  validator: (value) =>
                      value == null ? 'Sélectionnez un entrepôt actif.' : null,
                ),
                const SizedBox(height: AppTheme.spaceLarge),
                Text('Rôles attribués', style: theme.textTheme.titleMedium),
                Text(
                    _roles.isEmpty
                        ? 'Aucun rôle attribué'
                        : '${_roles.length} ${_roles.length == 1 ? 'rôle sélectionné' : 'rôles sélectionnés'}',
                    style: theme.textTheme.bodySmall),
                for (final role in _catalog)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: AppTheme.loliexpressRed,
                    title: Text(role['label'].toString()),
                    value: _roles.contains(role['code']),
                    onChanged: active
                        ? (selected) {
                            final code = role['code'] as String;
                            setState(() {
                              if (selected == true) {
                                _roles.add(code);
                              } else {
                                _roles.remove(code);
                              }
                            });
                          }
                        : null,
                  ),
                const SizedBox(height: AppTheme.spaceMedium),
                TextFormField(
                  controller: _phone,
                  enabled: active,
                  decoration: const InputDecoration(
                      labelText: 'Téléphone',
                      prefixIcon: Icon(Icons.phone_outlined)),
                  keyboardType: TextInputType.phone,
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                TextFormField(
                  controller: _company,
                  enabled: active,
                  decoration: const InputDecoration(
                      labelText: 'Société',
                      prefixIcon: Icon(Icons.business_outlined)),
                ),
              ],
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: AppTheme.spaceMedium),
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('Annuler')),
        FilledButton(
            onPressed: active ? _save : null,
            child: _saving
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Enregistrer')),
      ],
    );
  }
}
