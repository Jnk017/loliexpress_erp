import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import 'package:sizer/sizer.dart';

import '../../../services/user_management_service.dart';

class CreateUserDialog extends StatefulWidget {
  const CreateUserDialog({super.key});

  @override
  State<CreateUserDialog> createState() => _CreateUserDialogState();
}

class _CreateUserDialogState extends State<CreateUserDialog> {
  final _formKey = GlobalKey<FormState>();
  late final UserManagementService _userService = UserManagementService();

  final _emailController = TextEditingController();
  final _fullNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _companyNameController = TextEditingController();

  String _selectedRole = 'sales_rep';
  bool _isLoading = false;
  bool _useTemporaryPassword = false;
  final _temporaryPassword = TextEditingController();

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
        email: _emailController.text.trim(),
        fullName: _fullNameController.text.trim(),
        role: _selectedRole,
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
                DropdownButtonFormField<String>(
                  initialValue: _selectedRole,
                  decoration: InputDecoration(
                    labelText: 'Rôle *',
                    prefixIcon: const Icon(Icons.badge_outlined),
                  ),
                  items: const [
                    DropdownMenuItem(
                        value: 'sales_rep', child: Text('Commercial')),
                    DropdownMenuItem(
                        value: 'warehouse_staff', child: Text('Magasinier')),
                    DropdownMenuItem(
                        value: 'comptable', child: Text('Comptable')),
                    DropdownMenuItem(
                        value: 'acheteur', child: Text('Acheteur')),
                    DropdownMenuItem(
                        value: 'delivery_agent',
                        child: Text('Agent livraison')),
                    DropdownMenuItem(
                        value: 'b2b_customer', child: Text('Client')),
                  ],
                  onChanged: (value) {
                    setState(() => _selectedRole = value!);
                  },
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
                      onPressed: _isLoading ? null : _createUser,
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
