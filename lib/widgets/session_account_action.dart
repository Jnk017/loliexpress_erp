import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/auth_service.dart';
import '../presentation/settings_configuration/settings_configuration.dart';
import '../services/role_service.dart';

class SessionAccountAction extends StatelessWidget {
  const SessionAccountAction({super.key});

  Future<void> _show(BuildContext context) async {
    final auth = AuthService.instance;
    final details =
        Supabase.instance.client.rpc('get_my_session_account_details');
    final action = await showModalBottomSheet<String>(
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
              FutureBuilder<dynamic>(
                future: details,
                builder: (_, snapshot) {
                  final data = snapshot.data as Map?;
                  String value(Object? raw) {
                    final label =
                        raw is List ? raw.join(' · ') : raw?.toString().trim();
                    if (label != null && label.isNotEmpty) return label;
                    return snapshot.connectionState == ConnectionState.waiting
                        ? 'Chargement…'
                        : 'Non renseigné';
                  }

                  return Column(children: [
                    ListTile(
                      leading: const Icon(Icons.account_circle_outlined),
                      title:
                          Text(data?['full_name']?.toString() ?? 'Mon profil'),
                      subtitle: Text(auth.currentUser?.email ?? ''),
                    ),
                    for (final (label, icon, key) in const [
                      ('Téléphone', Icons.phone_outlined, 'phone'),
                      ('Rôle', Icons.badge_outlined, 'roles'),
                      ('Entrepôt', Icons.warehouse_outlined, 'warehouses'),
                      (
                        'Matricule',
                        Icons.assignment_ind_outlined,
                        'employee_code'
                      ),
                    ])
                      ListTile(
                          leading: Icon(icon),
                          title: Text(label),
                          subtitle: Text(value(data?[key]))),
                    if (snapshot.hasError)
                      const Text('Détails du profil indisponibles.'),
                  ]);
                },
              ),
              if (RoleService.instance.canAccess('/ai-assistant'))
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(sheet).pop('/ai-assistant');
                  },
                  icon: const Icon(Icons.auto_awesome_outlined),
                  label: const Text('Ouvrir Mariel'),
                ),
              if (Supabase.instance.client.auth.currentSession != null)
                TextButton.icon(
                  onPressed: () => Navigator.of(sheet).pop(
                    RoleService.instance.canAccess('/reports-analytics')
                        ? '/reports-analytics'
                        : '/individual-reports',
                  ),
                  icon: const Icon(Icons.bar_chart_outlined),
                  label: Text(
                      RoleService.instance.canAccess('/reports-analytics')
                          ? 'Rapports de gestion'
                          : 'Mes rapports'),
                ),
              if (Supabase.instance.client.auth.currentSession != null)
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(sheet).pop('/operation-journal');
                  },
                  icon: const Icon(Icons.history_outlined),
                  label: const Text('Journal des opérations'),
                ),
              TextButton.icon(
                onPressed: () => Navigator.of(sheet).pop('personal-settings'),
                icon: const Icon(Icons.settings_outlined),
                label: const Text('Réglages personnels'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(sheet).pop('logout'),
                icon: const Icon(Icons.logout),
                label: const Text('Se déconnecter'),
              ),
            ]),
      ))),
    );
    if (action == null || !context.mounted) return;
    if (action == 'personal-settings') {
      await Navigator.of(context, rootNavigator: true).push<void>(
        MaterialPageRoute(
            builder: (_) =>
                const SettingsConfigurationScreen(personalOnly: true)),
      );
      return;
    }
    if (action != 'logout') {
      Navigator.of(context, rootNavigator: true).pushNamed(action);
      return;
    }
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
