import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/role_service.dart';

class AccountTabWidget extends StatefulWidget {
  const AccountTabWidget({super.key});

  @override
  State<AccountTabWidget> createState() => _AccountTabWidgetState();
}

class _AccountTabWidgetState extends State<AccountTabWidget> {
  final _client = Supabase.instance.client;
  final _form = GlobalKey<FormState>();
  final _values = <String, String>{};
  late var _account = _load();
  bool _busy = false;

  Future<Map<String, dynamic>?> _load() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    return _client
        .from('customers')
        .select('company_name,contact_person,email,phone,address')
        .eq('user_id', uid)
        .eq('is_active', true)
        .maybeSingle();
  }

  Future<void> _save() async {
    final form = _form.currentState!;
    if (!form.validate()) return;
    form.save();
    setState(() => _busy = true);
    var message = 'Coordonnées enregistrées.';
    try {
      await _client.rpc('update_b2b_contact', params: {
        'p_contact': _values['contact_person'],
        'p_email': _values['email'],
        'p_phone': _values['phone'],
        'p_address': _values['address'],
      });
    } catch (_) {
      message = 'Vérifiez les coordonnées et réessayez.';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _logout() async {
    try {
      await _client.auth.signOut();
      RoleService.instance.setRole(null);
      if (mounted) {
        Navigator.of(context)
            .pushNamedAndRemoveUntil('/login-screen', (_) => false);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Déconnexion impossible.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      ListView(padding: const EdgeInsets.all(16), children: [
        FutureBuilder<Map<String, dynamic>?>(
            future: _account,
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              if (snapshot.hasError) {
                return OutlinedButton(
                    onPressed: () => setState(() => _account = _load()),
                    child: const Text('Réessayer le chargement'));
              }
              final row = snapshot.data;
              if (row == null) {
                return const Text(
                    'Ce compte n’est rattaché à aucune entreprise active.');
              }
              return Form(
                  key: _form,
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(row['company_name'] as String,
                            style: Theme.of(context).textTheme.titleLarge),
                        for (final (key, label, limit, required) in [
                          ('contact_person', 'Contact', 160, true),
                          ('email', 'E-mail', 254, false),
                          ('phone', 'Téléphone', 64, true),
                          ('address', 'Adresse', 500, false),
                        ])
                          Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: TextFormField(
                                initialValue: row[key] as String?,
                                maxLength: limit,
                                enabled: !_busy,
                                decoration: InputDecoration(
                                    labelText: label, counterText: ''),
                                validator: (value) =>
                                    required && (value ?? '').trim().isEmpty
                                        ? 'Champ requis'
                                        : null,
                                onSaved: (value) =>
                                    _values[key] = (value ?? '').trim(),
                              )),
                        const SizedBox(height: 12),
                        FilledButton(
                            onPressed: _busy ? null : _save,
                            child: const Text('Enregistrer')),
                      ]));
            }),
        const SizedBox(height: 16),
        OutlinedButton.icon(
            onPressed: _logout,
            icon: const Icon(Icons.logout),
            label: const Text('Se déconnecter')),
      ]);
}
