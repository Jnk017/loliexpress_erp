import '../../widgets/master_change_workflow.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/customer_service.dart';
import '../../services/role_service.dart';

class CustomerForm extends StatefulWidget {
  const CustomerForm(
      {super.key,
      this.customer,
      this.quickCreate = false,
      this.forInvoice = false});

  final Map<String, dynamic>? customer;
  final bool quickCreate;
  final bool forInvoice;

  @override
  State<CustomerForm> createState() => _CustomerFormState();
}

class _CustomerFormState extends State<CustomerForm> {
  final _form = GlobalKey<FormState>();
  final _values = <String, String?>{};
  bool _saving = false;
  String? _error;
  bool get _request => widget.customer != null && !MasterChanges.reviewer;

  late Future<List<Map<String, dynamic>>> _sites;
  String? _site;

  @override
  void initState() {
    super.initState();
    _site = widget.customer?['warehouse_id'] as String?;
    _sites = _loadSites();
  }

  Future<List<Map<String, dynamic>>> _loadSites() async {
    final client = Supabase.instance.client;
    final assigned = await client.rpc('assigned_warehouse') as String?;
    final rows = List<Map<String, dynamic>>.from(
        await client.rpc('list_accessible_warehouses') as List);
    if (mounted && _site == null) _site = assigned;
    return rows;
  }

  Future<void> _save() async {
    final form = _form.currentState!;
    if (_saving || !form.validate() || (!_request && _site == null)) return;
    form.save();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final customer = widget.customer;
      final data = <String, dynamic>{..._values, 'warehouse_id': _site};
      if (_request) data.remove('warehouse_id');
      if (widget.quickCreate) data['contact_person'] = data['company_name'];
      if (customer == null &&
          RoleService.instance.hasPermission('customers.assigned') &&
          !RoleService.instance.hasPermission('customers.full')) {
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
      final role = RoleService.instance;
      final invoiceCashier = customer == null &&
          widget.forInvoice &&
          role.hasPermission('invoices.manage') &&
          role.hasPermission('customers.manage') &&
          !role.hasPermission('customers.full') &&
          !role.hasPermission('customers.assigned');
      final saved = invoiceCashier
          ? Map<String, dynamic>.from(await Supabase.instance.client.rpc(
              'create_invoice_quick_customer',
              params: {
                'p_company_name': data['company_name'],
                'p_phone': data['phone'],
                'p_address': data['address'],
                'p_warehouse_id': data['warehouse_id'],
              },
            ) as Map)
          : customer == null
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
                if (!widget.quickCreate)
                  _field('contact_person', 'Personne de contact',
                      required: true),
                _field('phone', 'Téléphone',
                    required: true, keyboard: TextInputType.phone),
                if (!widget.quickCreate)
                  _field('email', 'E-mail (facultatif)',
                      keyboard: TextInputType.emailAddress),
                _field('address', 'Adresse', required: widget.quickCreate),
                if (!widget.quickCreate) _field('city', 'Ville'),
                if (!widget.quickCreate) _field('commune', 'Commune'),
                if (!widget.quickCreate) _field('quartier', 'Quartier'),
                if (!widget.quickCreate) _field('postal_code', 'Code postal'),
                FutureBuilder<List<Map<String, dynamic>>>(
                  future: _sites,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return TextButton.icon(
                        onPressed: () => setState(() => _sites = _loadSites()),
                        icon: const Icon(Icons.refresh),
                        label:
                            const Text('Entrepôts indisponibles · Réessayer'),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const LinearProgressIndicator();
                    }
                    final sites = snapshot.data!;
                    return DropdownButtonFormField<String>(
                      initialValue: sites.any((site) => site['id'] == _site)
                          ? _site
                          : null,
                      isExpanded: true,
                      decoration: const InputDecoration(
                          labelText: 'Entrepôt de rattachement *'),
                      items: [
                        for (final site in sites)
                          DropdownMenuItem(
                            value: site['id'] as String,
                            child: Text(site['name'] as String),
                          ),
                      ],
                      onChanged: _saving || _request
                          ? null
                          : (value) => setState(() => _site = value),
                      validator: (value) => !_request && value == null
                          ? 'Sélectionnez un entrepôt'
                          : null,
                    );
                  },
                ),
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
