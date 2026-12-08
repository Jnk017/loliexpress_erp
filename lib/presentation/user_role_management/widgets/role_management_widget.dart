import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import 'user_role_visuals.dart';

import '../../../services/user_management_service.dart';

class RoleManagementWidget extends StatefulWidget {
  final VoidCallback onRefresh;

  const RoleManagementWidget({
    super.key,
    required this.onRefresh,
  });

  @override
  State<RoleManagementWidget> createState() => _RoleManagementWidgetState();
}

class _RoleManagementWidgetState extends State<RoleManagementWidget> {
  final UserManagementService _userService = UserManagementService();
  Map<String, List<Map<String, dynamic>>> _roleUsers = {};
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadRoleData();
  }

  Future<void> _loadRoleData() async {
    setState(() => _isLoading = true);
    try {
      final users = await _userService.getAllUsers();
      if (!mounted) return;
      final roleMap = <String, List<Map<String, dynamic>>>{
        for (final role in userRoleVisuals.keys) role: [],
      };

      for (var user in users) {
        final role = user['role'].toString().toLowerCase();
        if (roleMap.containsKey(role)) {
          roleMap[role]!.add(user);
        }
      }

      setState(() {
        _roleUsers = roleMap;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Impossible de terminer l’opération. Réessayez.')),
        );
      }
    }
  }

  String _getRoleDescription(String role) {
    switch (role.toLowerCase()) {
      case 'admin':
        return 'Accès à l’ensemble du système, dont la gestion des utilisateurs et de la configuration.';
      case 'sales_rep':
        return 'Gestion des commandes, des clients et des comptes attribués.';
      case 'warehouse_staff':
        return 'Gestion du stock, des mouvements et des livraisons.';
      case 'comptable':
        return 'Gestion des dépenses, des paiements et des rapports financiers.';
      case 'acheteur':
        return 'Gestion des fournisseurs et des commandes d’achat.';
      case 'delivery_agent':
        return 'Accès aux tournées attribuées et confirmation des livraisons.';
      case 'b2b_customer':
        return 'Consultation des commandes et suivi des livraisons depuis le portail.';
      default:
        return '';
    }
  }

  List<String> _getRolePermissions(String role) {
    switch (role.toLowerCase()) {
      case 'admin':
        return [
          'Gestion des utilisateurs',
          'Configuration du système',
          'Rapports financiers',
          'Accès à tous les modules',
          'Export des données',
        ];
      case 'sales_rep':
        return [
          'Création de commandes de vente',
          'Gestion des clients',
          'Consultation des comptes attribués',
          'Génération des factures',
          'Rapports de vente',
        ];
      case 'warehouse_staff':
        return [
          'Gestion des stocks',
          'Mouvements de stock',
          'Suivi des livraisons',
          'Lecture des codes-barres',
          'Rapports de stock',
        ];
      case 'comptable':
        return [
          'Consultation du tableau de bord financier',
          'Approbation ou refus des dépenses',
          'Traitement des paiements',
          'Rapports financiers',
          'Consultation des créances',
        ];
      case 'acheteur':
        return [
          'Gestion des fournisseurs',
          'Création des bons de commande',
          'Consultation des niveaux de stock',
          'Rapports d’achat',
          'Factures fournisseurs',
        ];
      case 'delivery_agent':
        return [
          'Consultation des tournées attribuées',
          'Consultation des livraisons attribuées',
          'Confirmation des livraisons',
          'Accès aux documents de livraison',
        ];
      case 'b2b_customer':
        return [
          'Consultation de ses commandes',
          'Suivi des livraisons',
          'Accès aux documents',
          'Création de demandes d’assistance',
          'Consultation de son compte',
        ];
      default:
        return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    return _isLoading
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
            onRefresh: _loadRoleData,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(AppTheme.spaceLarge),
              children: [
                for (final role in userRoleVisuals.keys) _buildRoleCard(role),
              ],
            ),
          );
  }

  Widget _buildRoleCard(String role) {
    final users = _roleUsers[role] ?? [];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: AppTheme.spaceMedium),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: PageStorageKey(role),
        tilePadding: const EdgeInsets.symmetric(
            horizontal: AppTheme.spaceLarge, vertical: 6),
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: colors.onSurfaceVariant,
        collapsedIconColor: colors.onSurfaceVariant,
        leading: UserRoleIcon(role: role),
        title: Text(userRoleLabel(role), style: theme.textTheme.titleMedium),
        subtitle: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AppTheme.cardRadius),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Text(userCountLabel(users.length),
                    style: theme.textTheme.labelMedium),
              ),
            ),
          ),
        ),
        children: [
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(AppTheme.spaceLarge),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_getRoleDescription(role),
                    style: theme.textTheme.bodyMedium),
                const SizedBox(height: AppTheme.spaceLarge),
                Text('Autorisations', style: theme.textTheme.titleSmall),
                for (final permission in _getRolePermissions(role))
                  Padding(
                    padding: const EdgeInsets.only(top: AppTheme.spaceSmall),
                    child: Row(
                      children: [
                        Icon(Icons.check,
                            size: 16, color: colors.onSurfaceVariant),
                        const SizedBox(width: AppTheme.spaceSmall),
                        Expanded(
                            child: Text(permission,
                                style: theme.textTheme.bodySmall)),
                      ],
                    ),
                  ),
                if (users.isNotEmpty) ...[
                  const SizedBox(height: AppTheme.spaceLarge),
                  Text('Utilisateurs', style: theme.textTheme.titleSmall),
                  for (final user in users)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.person_outline),
                      title:
                          Text(user['full_name']?.toString() ?? 'Utilisateur'),
                      subtitle: Text(user['email']?.toString() ?? ''),
                      trailing:
                          UserStatusBadge(active: user['is_active'] == true),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
