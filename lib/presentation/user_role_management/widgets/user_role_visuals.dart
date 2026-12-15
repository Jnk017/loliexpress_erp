import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

const userRoleVisuals = <String, (String, IconData)>{
  'site_manager': ('Gérant de site', Icons.store_outlined),
  'manager': ('Manager global', Icons.manage_accounts_outlined),
  'cashier': ('Caissier', Icons.point_of_sale_outlined),
  'waiter': ('Serveur', Icons.room_service_outlined),
  'chef': ('Chef cuisinier', Icons.restaurant_outlined),
  'admin': ('Administration', Icons.admin_panel_settings_outlined),
  'sales_rep': ('Équipe commerciale', Icons.business_center_outlined),
  'warehouse_staff': ('Équipe entrepôt', Icons.warehouse_outlined),
  'comptable': ('Comptabilité', Icons.account_balance_outlined),
  'acheteur': ('Achats', Icons.shopping_cart_outlined),
  'delivery_agent': ('Livraison', Icons.local_shipping_outlined),
  'b2b_customer': ('Clients B2B', Icons.shopping_bag_outlined),
};

String userRoleLabel(String role) =>
    userRoleVisuals[role.toLowerCase()]?.$1 ?? role.replaceAll('_', ' ');

String userCountLabel(int count) =>
    '$count ${count > 1 ? 'utilisateurs' : 'utilisateur'}';

class UserStatusBadge extends StatelessWidget {
  const UserStatusBadge({super.key, required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textColor =
        active ? AppTheme.positive(context) : colors.onSurfaceVariant;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: active
            ? Color.alphaBlend(
                textColor.withValues(alpha: 0.13), colors.surface)
            : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(
          active ? 'Actif' : 'Inactif',
          style: theme.textTheme.labelMedium?.copyWith(color: textColor),
        ),
      ),
    );
  }
}

class UserRoleIcon extends StatelessWidget {
  const UserRoleIcon({super.key, required this.role});

  final String role;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppTheme.fieldRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: Icon(
          userRoleVisuals[role]?.$2 ?? Icons.person_outline,
          color: colors.onSurface,
          size: 20,
        ),
      ),
    );
  }
}
