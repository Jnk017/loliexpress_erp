import '../../widgets/master_change_workflow.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/customer_service.dart';
import '../../services/role_service.dart';

class CustomerForm extends StatefulWidget {
  const CustomerForm({super.key, this.customer});

  final Map<String, dynamic>? customer;

  @override
  State<CustomerForm> createState() => _CustomerFormState();
}

class _CustomerFormState extends State<CustomerForm> {
  final _form = GlobalKey<FormState>();
  final _values = <String, String?>{};
  bool _saving = false;
  String? _error;
  bool get _request => widget.customer != null && !MasterChanges.reviewer;

  Future<void> _save() async {
    final form = _form.currentState!;
    if (_saving || !form.validate()) return;
    form.save();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final customer = widget.customer;
      final data = <String, dynamic>{..._values};
      if (customer == null &&
          RoleService.instance.currentRole == UserRole.salesRep) {
        data['commercial_id'] = Supabase.instance.client.auth.currentUser?.id;
      }
      if (_request) {
        await MasterChanges.submit('customer', customer!['id'] as String, data);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Demande envoyée pour validation.')));
          Navigator.of(context).pop(customer);
        }
        return;
      }
      final saved = customer == null
          ? await CustomerService.instance.createCustomer(data)
          : await CustomerService.instance
              .updateCustomer(customer['id'] as String, data);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _request
              ? MasterChanges.error(error)
              : 'Impossible d’enregistrer le client. Vérifiez les informations et réessayez.';
          _saving = false;
        });
      }
    }
  }

  Widget _field(
    String key,
    String label, {
    bool required = false,
    TextInputType keyboard = TextInputType.text,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        enabled: !_saving,
        initialValue: widget.customer?[key] as String?,
        decoration: InputDecoration(labelText: required ? '$label *' : label),
        keyboardType: keyboard,
        validator: (value) {
          final text = value?.trim() ?? '';
          if (required && text.isEmpty) return 'Champ requis';
          if (key == 'email' &&
              text.isNotEmpty &&
              !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(text)) {
            return 'Indiquez une adresse e-mail valide';
          }
          return null;
        },
        onSaved: (value) {
          final text = value?.trim() ?? '';
          _values[key] = text.isEmpty ? null : text;
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
            title: Text(widget.customer == null
                ? 'Ajouter un client'
                : 'Modifier le client')),
        body: SafeArea(
          child: Form(
            key: _form,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (widget.customer?['id'] case final String id)
                  MasterChangeBanner(entity: 'customer', id: id),
                _field('company_name', 'Nom de l’entreprise', required: true),
                _field('contact_person', 'Personne de contact', required: true),
                _field('phone', 'Téléphone',
                    required: true, keyboard: TextInputType.phone),
                _field('email', 'E-mail (facultatif)',
                    keyboard: TextInputType.emailAddress),
                _field('address', 'Adresse'),
                _field('city', 'Ville'),
                _field('commune', 'Commune'),
                _field('quartier', 'Quartier'),
                _field('postal_code', 'Code postal'),
                if (_error != null)
                  Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving
                      ? 'Enregistrement…'
                      : _request
                          ? 'Demander la modification'
                          : 'Enregistrer'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
