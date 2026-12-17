import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import 'package:sizer/sizer.dart';

import '../../../services/user_management_service.dart';
import 'user_site_fields.dart';

class CreateUserDialog extends StatefulWidget {
  const CreateUserDialog({super.key, this.service, this.employee});

  final UserManagementService? service;
  final Map<String, dynamic>? employee;

  @override
  State<CreateUserDialog> createState() => _CreateUserDialogState();
}

class _CreateUserDialogState extends State<CreateUserDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _userService = widget.service ?? UserManagementService();

  final _emailController = TextEditingController();
  final _fullNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _companyNameController = TextEditingController();

  final _roles = <String>{};
  Set<String> _sites = {};
  List<Map<String, dynamic>> _roleOptions = [];
  List<Map<String, dynamic>> _warehouses = [];
  bool _optionsLoading = true;
  bool _optionsFailed = false;

  bool _isLoading = false;
  bool _useTemporaryPassword = false;
  final _temporaryPassword = TextEditingController();

  @override
  void initState() {
    super.initState();
    final employee = widget.employee;
    if (employee != null) {
      _emailController.text = employee['email'] as String? ?? '';
      _fullNameController.text = employee['full_name'] as String? ?? '';
      _phoneController.text = employee['phone'] as String? ?? '';
      final site = employee['warehouse_id'] as String?;
      if (site != null) _sites = {site};
    }
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    setState(() {
      _optionsLoading = true;
      _optionsFailed = false;
    });
    try {
      final options = await _userService.getUserEditorOptions();
      if (!mounted) return;
      setState(() {
        _roleOptions =
            options.roles.where((role) => role['code'] != 'admin').toList();
        _warehouses = options.warehouses;
        _optionsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _optionsLoading = false;
        _optionsFailed = true;
      });
    }
  }

  @override
  void dispose() {
    _temporaryPassword.dispose();
    _emailController.dispose();
    _fullNameController.dispose();
    _phoneController.dispose();
    _companyNameController.dispose();
    super.dispose();
  }

  Future<void> _createUser() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);

    try {
      await _userService.createUser(
        employeeId: widget.employee?['id'] as String?,
        email: _emailController.text.trim(),
        fullName: _fullNameController.text.trim(),
        roles: _roles.toList()..sort(),
        warehouseIds: UserSiteFields.selectionForSave(_roles, _sites),
        temporaryPassword:
            _useTemporaryPassword ? _temporaryPassword.text : null,
        phone: _phoneController.text.trim().isEmpty
            ? null
            : _phoneController.text.trim(),
        companyName: _companyNameController.text.trim().isEmpty
            ? null
            : _companyNameController.text.trim(),
      );

      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(_useTemporaryPassword
                  ? 'Compte créé. Le changement du mot de passe sera obligatoire.'
                  : 'Invitation envoyée avec succès')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Impossible de terminer l’opération. Réessayez.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Dialog(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.spaceLarge),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.person_add_outlined,
                        color: colors.onSurface, size: 22),
                    SizedBox(width: 2.w),
                    Expanded(
                      child: Text(
                        'Créer un utilisateur',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                SizedBox(height: 3.h),
                TextFormField(
                  controller: _fullNameController,
                  decoration: InputDecoration(
                    labelText: 'Nom complet *',
                    prefixIcon: const Icon(Icons.person_outline),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Indiquez le nom complet';
                    }
                    return null;
                  },
                ),
                SizedBox(height: 2.h),
                TextFormField(
                  controller: _emailController,
                  decoration: InputDecoration(
                    labelText: 'Adresse e-mail *',
                    prefixIcon: const Icon(Icons.email_outlined),
                  ),
                  keyboardType: TextInputType.emailAddress,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Indiquez l’adresse e-mail';
                    }
                    if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$')
                        .hasMatch(value)) {
                      return 'Adresse e-mail invalide';
                    }
                    return null;
                  },
                ),
                SizedBox(height: 2.h),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Utiliser un mot de passe temporaire'),
                  value: _useTemporaryPassword,
                  onChanged: _isLoading
                      ? null
                      : (value) => setState(() {
                            _useTemporaryPassword = value;
                            _temporaryPassword.clear();
                          }),
                ),
                if (_useTemporaryPassword)
                  TextFormField(
                    controller: _temporaryPassword,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Mot de passe temporaire',
                      helperText: 'À changer dès la première connexion.',
                    ),
                    validator: (value) {
                      if ((value?.trim().length ?? 0) < 12 ||
                          utf8.encode(value ?? '').length > 72) {
                        return 'Entre 12 caractères et 72 octets.';
                      }
                      return null;
                    },
                  )
                else
                  const Text(
                    'Un lien sécurisé d’invitation sera envoyé par Supabase. '
                    'L’utilisateur choisira lui-même son mot de passe.',
                  ),
                SizedBox(height: 2.h),
                Text('Rôles attribués', style: theme.textTheme.titleMedium),
                if (_optionsLoading) const LinearProgressIndicator(),
                if (_optionsFailed)
                  TextButton(
                      onPressed: _loadOptions,
                      child: const Text(
                          'Réessayer le chargement des rôles et sites')),
                for (final role in _roleOptions)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: AppTheme.loliexpressRed,
                    title: Text(role['label'].toString()),
                    value: _roles.contains(role['code']),
                    onChanged: _isLoading
                        ? null
                        : (selected) => setState(() {
                              final code = role['code'] as String;
                              if (selected == true) {
                                _roles.add(code);
                              } else {
                                _roles.remove(code);
                              }
                            }),
                  ),
                UserSiteFields(
                  roles: _roles,
                  warehouses: _warehouses,
                  selected: _sites,
                  enabled: !_isLoading,
                  onChanged: (sites) => setState(() => _sites = sites),
                ),
                SizedBox(height: 2.h),
                TextFormField(
                  controller: _phoneController,
                  decoration: InputDecoration(
                    labelText: 'Téléphone',
                    prefixIcon: const Icon(Icons.phone_outlined),
                  ),
                  keyboardType: TextInputType.phone,
                ),
                SizedBox(height: 2.h),
                TextFormField(
                  controller: _companyNameController,
                  decoration: InputDecoration(
                    labelText: 'Entreprise',
                    prefixIcon: const Icon(Icons.business_outlined),
                  ),
                ),
                SizedBox(height: 3.h),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: AppTheme.spaceSmall,
                  overflowSpacing: AppTheme.spaceSmall,
                  children: [
                    TextButton(
                      onPressed:
                          _isLoading ? null : () => Navigator.pop(context),
                      child: const Text('Annuler'),
                    ),
                    FilledButton(
                      onPressed: _isLoading || _optionsLoading || _roles.isEmpty
                          ? null
                          : _createUser,
                      child: _isLoading
                          ? SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(
                                color: colors.onSurfaceVariant,
                                strokeWidth: 2,
                              ),
                            )
                          : const Text('Créer'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
