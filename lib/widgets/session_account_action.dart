import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/auth_service.dart';
import '../services/role_service.dart';

class SessionAccountAction extends StatelessWidget {
  const SessionAccountAction({super.key});

  Future<void> _show(BuildContext context) async {
    final auth = AuthService.instance;
    final isDriver = RoleService.instance.hasPermission('deliveries.assigned');
    final details = auth.getUserProfile();
    final delivery = isDriver
        ? Supabase.instance.client.rpc('get_my_delivery_profile')
        : null;
    final logout = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
          child: SingleChildScrollView(
              child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FutureBuilder<Map<String, dynamic>?>(
                future: details,
                builder: (_, snapshot) => ListTile(
                  leading: const Icon(Icons.account_circle_outlined),
                  title: Text(
                      snapshot.data?['full_name'] as String? ?? 'Mon profil'),
                  subtitle: Text(auth.currentUser?.email ?? ''),
                ),
              ),
              if (isDriver) ...[
                FutureBuilder<Map<String, dynamic>?>(
                  future: details,
                  builder: (_, snapshot) => Column(
                    children: [
                      ListTile(
                          leading: const Icon(Icons.phone_outlined),
                          title: const Text('Téléphone'),
                          subtitle: Text(snapshot.data?['phone']?.toString() ??
                              'Non renseigné')),
                      const ListTile(
                          leading: Icon(Icons.badge_outlined),
                          title: Text('Livreur'),
                          subtitle: Text('Rôle')),
                    ],
                  ),
                ),
                FutureBuilder<dynamic>(
                  future: delivery,
                  builder: (_, snapshot) {
                    final data = snapshot.data as Map?;
                    final missing =
                        snapshot.connectionState == ConnectionState.waiting
                            ? 'Chargement…'
                            : 'Non renseigné';
                    return Column(children: [
                      ListTile(
                          leading: const Icon(Icons.warehouse_outlined),
                          title: const Text('Entrepôt'),
                          subtitle: Text(
                              data?['warehouse_name']?.toString() ?? missing)),
                      ListTile(
                          leading: const Icon(Icons.assignment_ind_outlined),
                          title: const Text('Matricule'),
                          subtitle: Text(
                              data?['employee_code']?.toString() ?? missing)),
                    ]);
                  },
                ),
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(sheet).pop();
                    Navigator.of(context).pushNamed('/ai-assistant');
                  },
                  icon: const Icon(Icons.auto_awesome_outlined),
                  label: const Text('Ouvrir Mariel'),
                ),
              ],
              OutlinedButton.icon(
                onPressed: () => Navigator.of(sheet).pop(true),
                icon: const Icon(Icons.logout),
                label: const Text('Se déconnecter'),
              ),
            ]),
      ))),
    );
    if (logout != true || !context.mounted) return;
    try {
      await auth.signOut();
      RoleService.instance.setRole(null);
      if (context.mounted) {
        Navigator.of(context)
            .pushNamedAndRemoveUntil('/login-screen', (_) => false);
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Déconnexion impossible. Réessayez.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
        onPressed: () => _show(context),
        icon: const Icon(Icons.account_circle_outlined),
        tooltip: 'Mon profil',
      );
}
