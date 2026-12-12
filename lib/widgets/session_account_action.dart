import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/role_service.dart';

class SessionAccountAction extends StatelessWidget {
  const SessionAccountAction({super.key});

  Future<void> _show(BuildContext context) async {
    final auth = AuthService.instance;
    final details = auth.getUserProfile();
    final logout = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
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
              OutlinedButton.icon(
                onPressed: () => Navigator.of(sheet).pop(true),
                icon: const Icon(Icons.logout),
                label: const Text('Se déconnecter'),
              ),
            ]),
      )),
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
