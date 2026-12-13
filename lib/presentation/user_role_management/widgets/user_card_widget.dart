import 'package:flutter/material.dart';

import '../../../services/user_management_service.dart';
import '../../../theme/app_theme.dart';
import 'user_role_visuals.dart';

enum _UserAction { resetPassword, toggleStatus }

class UserCardWidget extends StatelessWidget {
  const UserCardWidget({
    super.key,
    required this.user,
    required this.onEdit,
    required this.onToggleStatus,
    required this.onResetPassword,
  });

  final Map<String, dynamic> user;
  final VoidCallback onEdit;
  final VoidCallback onToggleStatus;
  final VoidCallback onResetPassword;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isActive = user['is_active'] != false;
    final roles = assignedUserRoles(user);
    final sites = assignedUserWarehouses(user);
    final avatar = user['avatar_url'] as String?;
    final contacts = [
      if (user['phone'] case final String phone when phone.trim().isNotEmpty)
        (Icons.phone_outlined, phone),
      if (user['company_name'] case final String company
          when company.trim().isNotEmpty)
        (Icons.business_outlined, company),
    ];
    final avatarFallback =
        Icon(Icons.person_outline, color: colors.onSurface, size: 20);

    return Card(
      margin: const EdgeInsets.only(bottom: AppTheme.spaceMedium),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: colors.surfaceContainerHighest,
                  child: avatar == null || avatar.isEmpty
                      ? avatarFallback
                      : ClipOval(
                          child: Image.network(
                            avatar,
                            width: 40,
                            height: 40,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) =>
                                avatarFallback,
                          ),
                        ),
                ),
                const SizedBox(width: AppTheme.spaceMedium),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(user['full_name']?.toString() ?? 'Utilisateur',
                          style: theme.textTheme.titleMedium),
                      Text(user['email']?.toString() ?? '',
                          style: theme.textTheme.bodySmall, softWrap: true),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Modifier',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: onEdit,
                ),
                PopupMenuButton<_UserAction>(
                  tooltip: 'Options du compte',
                  icon: const Icon(Icons.more_vert, size: 20),
                  onSelected: (action) => switch (action) {
                    _UserAction.resetPassword => onResetPassword(),
                    _UserAction.toggleStatus => onToggleStatus(),
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: _UserAction.resetPassword,
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.lock_reset_outlined),
                        title: Text('Réinitialiser le mot de passe'),
                      ),
                    ),
                    PopupMenuItem(
                      value: _UserAction.toggleStatus,
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(isActive
                            ? Icons.block
                            : Icons.check_circle_outline),
                        title: Text(isActive ? 'Désactiver' : 'Activer'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: AppTheme.spaceMedium),
            Wrap(
              spacing: AppTheme.spaceMedium,
              runSpacing: AppTheme.spaceSmall,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (roles.isEmpty)
                  Text('Aucun rôle attribué', style: theme.textTheme.bodySmall),
                if (roles.length == 1)
                  Text(userRoleLabel(roles.single),
                      style: theme.textTheme.titleSmall),
                if (roles.length > 1)
                  Tooltip(
                    message: roles.map(userRoleLabel).join(', '),
                    child: Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.badge_outlined, size: 16),
                      label: Text('${roles.length} rôles'),
                    ),
                  ),
                if (userSiteScope(roles.toSet()) == UserSiteScope.global ||
                    sites.length > 1)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.warehouse_outlined, size: 16),
                    label: Text(
                        userSiteScope(roles.toSet()) == UserSiteScope.global
                            ? 'Tous les sites'
                            : '${sites.length} sites'),
                  ),
                UserStatusBadge(active: isActive),
              ],
            ),
            for (final (icon, value) in contacts)
              Padding(
                padding: const EdgeInsets.only(top: AppTheme.spaceSmall),
                child: Row(
                  children: [
                    Icon(icon, size: 16, color: colors.onSurfaceVariant),
                    const SizedBox(width: AppTheme.spaceSmall),
                    Expanded(
                        child: Text(value, style: theme.textTheme.bodySmall)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
