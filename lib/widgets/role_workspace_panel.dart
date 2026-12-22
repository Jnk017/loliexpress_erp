import '../theme/app_theme.dart';
import 'responsive_card_grid.dart';
import 'workspace_action_card.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/role_service.dart';
import '../services/order_service.dart';

typedef _WorkspaceAction = ({String title, String route, IconData icon});
typedef _SetupTask = ({String key, String title, String route});

class RoleWorkspacePanel extends StatefulWidget {
  const RoleWorkspacePanel({
    super.key,
    this.onNewPurchase,
    this.additionalCards = const [],
    this.grouped = false,
  });

  final Future<void> Function()? onNewPurchase;
  final List<Widget> additionalCards;
  final bool grouped;

  @override
  State<RoleWorkspacePanel> createState() => _RoleWorkspacePanelState();
}

class _RoleWorkspacePanelState extends State<RoleWorkspacePanel> {
  UserRole get _role => RoleService.instance.currentRole;
  Future<Map<String, dynamic>>? _progress;

  List<_WorkspaceAction> get _actions => switch (_role) {
        UserRole.salesRep => const [
            (
              title: 'Nouvelle commande',
              route: '/sales-order-processing',
              icon: Icons.shopping_cart_outlined,
            ),
            (
              title: 'Clients',
              route: '/customer-management',
              icon: Icons.people_outline,
            ),
            (
              title: 'Catalogue',
              route: '/product-catalog',
              icon: Icons.inventory_2_outlined,
            ),
          ],
        UserRole.comptable => const [
            (
              title: 'Factures et encaissements',
              route: '/invoice-generation',
              icon: Icons.receipt_long_outlined,
            ),
            (
              title: 'Dépenses',
              route: '/expenses',
              icon: Icons.payments_outlined
            ),
            (
              title: 'Rapports',
              route: '/reports-analytics',
              icon: Icons.bar_chart_outlined,
            ),
            (
              title: 'Achats',
              route: '/purchases',
              icon: Icons.shopping_bag_outlined
            ),
          ],
        UserRole.acheteur => const [
            (
              title: 'Nouvel achat',
              route: '/purchases',
              icon: Icons.add_shopping_cart,
            ),
            (
              title: 'Catalogue',
              route: '/product-catalog',
              icon: Icons.inventory_2_outlined,
            ),
            (
              title: 'Stock',
              route: '/inventory-management',
              icon: Icons.warehouse_outlined,
            ),
          ],
        UserRole.admin => const [
            (
              title: 'Ventes',
              route: '/sales-order-processing',
              icon: Icons.shopping_cart_outlined,
            ),
            (
              title: 'Factures et encaissements',
              route: '/invoice-generation',
              icon: Icons.receipt_long_outlined,
            ),
            (
              title: 'Achats',
              route: '/purchases',
              icon: Icons.shopping_bag_outlined
            ),
            (
              title: 'Stock',
              route: '/inventory-management',
              icon: Icons.inventory_2_outlined,
            ),
            (
              title: 'Clients',
              route: '/customer-management',
              icon: Icons.people_outline,
            ),
            (
              title: 'Catalogue',
              route: '/product-catalog',
              icon: Icons.list_alt
            ),
            (
              title: 'Dépenses',
              route: '/expenses',
              icon: Icons.payments_outlined
            ),
            (
              title: 'Utilisateurs',
              route: '/user-role-management',
              icon: Icons.manage_accounts_outlined,
            ),
            (title: 'Audit', route: '/audit-log', icon: Icons.history_outlined),
            (
              title: 'Sécurité',
              route: '/security-dashboard',
              icon: Icons.security_outlined,
            ),
            (
              title: 'Paramètres',
              route: '/settings-configuration',
              icon: Icons.settings_outlined,
            ),
          ],
        _ => const [],
      };

  List<_SetupTask> get _tasks => switch (_role) {
        UserRole.salesRep => const [
            (
              key: 'assigned_customer',
              title: 'Sélectionner un client attribué',
              route: '/sales-order-processing',
            ),
            (
              key: 'first_order',
              title: 'Créer une première commande',
              route: '/sales-order-processing',
            ),
          ],
        UserRole.comptable => const [
            (
              key: 'company_profile',
              title: 'Vérifier le profil de la société',
              route: '/settings-configuration',
            ),
            (
              key: 'first_invoice',
              title: 'Émettre une première facture',
              route: '/invoice-generation',
            ),
            (
              key: 'first_payment',
              title: 'Enregistrer un premier encaissement',
              route: '/invoice-generation',
            ),
          ],
        UserRole.acheteur => const [
            (
              key: 'first_supplier',
              title: 'Avoir un fournisseur actif',
              route: ''
            ),
            (
              key: 'first_purchase',
              title: 'Créer un premier achat',
              route: '/purchases',
            ),
          ],
        UserRole.admin => const [
            (
              key: 'company_profile',
              title: 'Renseigner le profil de la société',
              route: '/settings-configuration',
            ),
            (
              key: 'first_product',
              title: 'Ajouter un premier article',
              route: '/product-catalog',
            ),
            (
              key: 'first_invoice',
              title: 'Émettre une première facture',
              route: '/invoice-generation',
            ),
          ],
        _ => const [],
      };

  @override
  void initState() {
    super.initState();
    if (_tasks.isNotEmpty) _progress = _load();
  }

  Future<Map<String, dynamic>> _load() async {
    if (_role == UserRole.salesRep &&
        RoleService.instance.hasPermission('orders.assigned')) {
      final progress = await OrderService.instance.getSalesRepPerformance();
      return {
        'assigned_customer': (progress['active_customers'] as num) > 0,
        'first_order': progress['first_order'] == true,
      };
    }
    final data = await Supabase.instance.client.rpc(
      'get_workspace_setup_progress',
    );
    return Map<String, dynamic>.from(data as Map);
  }

  void _reloadProgress() {
    final next = _load();
    setState(() {
      _progress = next;
    });
  }

  Future<void> _open(String route, {Object? arguments}) async {
    if (!RoleService.instance.canAccess(route)) return;
    if (route == '/purchases' && widget.onNewPurchase != null) {
      await widget.onNewPurchase!();
    } else {
      await Navigator.pushNamed(context, route, arguments: arguments);
    }
    if (mounted && _tasks.isNotEmpty) {
      _reloadProgress();
    }
  }

  String _domain(String route) => switch (route) {
        '/financial-dashboard' ||
        '/reports-analytics' ||
        '/expenses' ||
        '/invoice-generation' ||
        '/supplier-rebates' =>
          'Finance et trésorerie',
        '/sales-order-processing' ||
        '/purchases' ||
        '/inventory-management' ||
        '/restaurant-management' ||
        '/restaurant-kds' ||
        '/delivery-management' =>
          'Opérations',
        '/customer-management' ||
        '/product-catalog' ||
        '/supplier-management' =>
          'Référentiels',
        '/personnel' => 'RH',
        _ => 'Administration',
      };

  Widget _card(_WorkspaceAction action) => WorkspaceActionCard(
        icon: Icon(action.icon),
        label: action.title,
        onPressed: () => _open(action.route),
      );

  @override
  Widget build(BuildContext context) {
    final actions = <String, _WorkspaceAction>{
      for (final item in _actions)
        if (RoleService.instance.canAccess(item.route)) item.route: item,
    };
    for (final item in const <_WorkspaceAction>[
      (
        title: 'Nouvelle commande',
        route: '/sales-order-processing',
        icon: Icons.shopping_cart_outlined,
      ),
      (
        title: 'Factures et encaissements',
        route: '/invoice-generation',
        icon: Icons.receipt_long_outlined,
      ),
      (
        title: 'Achats et réceptions',
        route: '/purchases',
        icon: Icons.inventory_2_outlined,
      ),
      (
        title: 'Stock',
        route: '/inventory-management',
        icon: Icons.warehouse_outlined,
      ),
      (
        title: 'Clients',
        route: '/customer-management',
        icon: Icons.people_outline,
      ),
      (title: 'Catalogue', route: '/product-catalog', icon: Icons.list_alt),
      (title: 'Dépenses', route: '/expenses', icon: Icons.payments_outlined),
      (
        title: 'Trésorerie',
        route: '/financial-dashboard',
        icon: Icons.account_balance_wallet_outlined,
      ),
      (
        title: 'Ristournes fournisseurs',
        route: '/supplier-rebates',
        icon: Icons.percent,
      ),
      (
        title: 'Rapports',
        route: '/reports-analytics',
        icon: Icons.bar_chart_outlined,
      ),
      (title: 'Personnel', route: '/personnel', icon: Icons.badge_outlined),
      (
        title: 'Restaurant',
        route: '/restaurant-management',
        icon: Icons.restaurant_outlined,
      ),
      (
        title: 'Préparation cuisine',
        route: '/restaurant-kds',
        icon: Icons.soup_kitchen_outlined,
      ),
      (
        title: 'Livraisons',
        route: '/delivery-tracking',
        icon: Icons.local_shipping_outlined,
      ),
    ]) {
      if (RoleService.instance.canAccess(item.route) &&
          (item.route != '/restaurant-kds' ||
              !RoleService.instance.canAccess('/restaurant-management'))) {
        actions.putIfAbsent(item.route, () => item);
      }
    }
    if (actions.isEmpty && widget.additionalCards.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: AppTheme.spaceSmall),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Espace de travail',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (_role != UserRole.admin)
                  PopupMenuButton<String>(
                    tooltip: 'Navigation par métier',
                    icon: const Icon(Icons.menu),
                    onSelected: _open,
                    itemBuilder: (_) => [
                      for (final action in actions.values)
                        PopupMenuItem(
                          value: action.route,
                          child: Text(action.title),
                        ),
                      if (RoleService.instance.canAccess(
                        '/settings-configuration',
                      ))
                        const PopupMenuItem(
                          value: '/settings-configuration',
                          child: Text('Paramètres'),
                        ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: AppTheme.spaceMedium),
            if (widget.grouped) ...[
              for (final domain in const [
                'Finance et trésorerie',
                'Opérations',
                'Référentiels',
                'RH',
                'Administration',
              ])
                if (actions.values.any(
                      (action) => _domain(action.route) == domain,
                    ) ||
                    domain == 'Administration' &&
                        widget.additionalCards.isNotEmpty)
                  ExpansionTile(
                    title: Text(domain),
                    initiallyExpanded: domain == 'Finance et trésorerie',
                    children: [
                      ResponsiveCardGrid(
                        children: [
                          for (final action in actions.values)
                            if (_domain(action.route) == domain) _card(action),
                          if (domain == 'Administration')
                            ...widget.additionalCards,
                        ],
                      ),
                    ],
                  ),
            ] else
              ResponsiveCardGrid(
                children: [
                  for (final action in actions.values)
                    WorkspaceActionCard(
                      icon: Icon(action.icon),
                      accent: switch (action.route) {
                        '/sales-order-processing' => const Color(
                            0xff319267,
                          ),
                        '/inventory-management' => const Color(0xff4176ba),
                        '/expenses' => const Color(0xffc17528),
                        '/purchases' => const Color(0xff8c67b5),
                        _ => null,
                      },
                      label: action.title,
                      onPressed: () => _open(action.route),
                    ),
                  ...widget.additionalCards,
                ],
              ),
            const SizedBox(height: AppTheme.spaceMedium),
            if (_tasks.isNotEmpty)
              FutureBuilder<Map<String, dynamic>>(
                future: _progress,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return TextButton.icon(
                      onPressed: _reloadProgress,
                      icon: const Icon(Icons.refresh),
                      label: const Text(
                        'Réessayer de charger la mise en route',
                      ),
                    );
                  }
                  if (!snapshot.hasData) return const LinearProgressIndicator();
                  final progress = snapshot.data!;
                  final tasks = _tasks;
                  final done =
                      tasks.where((task) => progress[task.key] == true).length;
                  if (widget.grouped && done == tasks.length) {
                    return const SizedBox.shrink();
                  }
                  return ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: Text('Mise en route · $done/${tasks.length}'),
                    initiallyExpanded: done < tasks.length,
                    children: [
                      for (final task in tasks)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            progress[task.key] == true
                                ? Icons.check_circle_outline
                                : Icons.radio_button_unchecked,
                            color: progress[task.key] == true
                                ? AppTheme.positive(context)
                                : colors.outline,
                          ),
                          title: Text(task.title),
                          subtitle: task.key == 'assigned_customer' &&
                                  progress[task.key] != true
                              ? Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: TextButton.icon(
                                    icon: const Icon(
                                      Icons.person_add_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Nouveau client'),
                                    onPressed: () => _open(
                                      task.route,
                                      arguments: 'nouveau-client',
                                    ),
                                  ),
                                )
                              : null,
                          onTap: task.route.isNotEmpty &&
                                  RoleService.instance.canAccess(task.route)
                              ? () => _open(task.route)
                              : null,
                        ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
