import 'package:flutter/material.dart';
import 'auth_service.dart';

enum UserRole {
  admin,
  salesRep,
  warehouseStaff,
  customer,
  comptable,
  acheteur,
  deliveryAgent,
  unknown,
}

class RoleService {
  static RoleService? _instance;
  static RoleService get instance => _instance ??= RoleService._();
  RoleService._();

  UserRole _currentRole = UserRole.unknown;
  UserRole get currentRole => _currentRole;

  Set<String> _permissions = const {};
  bool hasPermission(String permission) => _permissions.contains(permission);

  static const _routesByPermission = {
    '/admin-dashboard': ['security.admin'],
    '/main-dashboard': [
      'sales.pos',
      'sales.backoffice',
      'orders.assigned',
      'finance.reports',
    ],
    '/audit-log': ['audit.read'],
    '/security-dashboard': ['security.admin'],
    '/user-role-management': ['users.manage_roles'],
    '/customer-management': [
      'customers.accounting',
      'customers.full',
      'customers.assigned',
      'customers.manage',
    ],
    '/customer-portal': ['customer.portal'],
    '/sales-order-processing': [
      'sales.pos',
      'orders.assigned',
      'sales.backoffice',
      'customer.portal',
    ],
    '/product-catalog': [
      'catalog.read',
      'sales.pos',
      'stock.manage',
      'customer.portal',
    ],
    '/inventory-management': ['stock.read'],
    '/purchases': ['purchases.manage', 'purchases.receive', 'purchases.settle'],
    '/personnel': ['personnel.manage'],
    '/restaurant-management': ['restaurant.manage'],
    '/restaurant-pos': ['restaurant.pos'],
    '/restaurant-kds': ['restaurant.kds'],
    '/expenses': [
      'finance.expenses.request',
      'finance.expenses.approve',
      'finance.expenses.pay',
      'finance.expenses.pay_site_cash',
    ],
    '/reports-analytics': ['finance.reports', 'reports.site'],
    '/financial-dashboard': ['finance.reports', 'reports.site'],
    '/supplier-rebates': ['finance.rebates'],
    '/delivery-tracking': ['deliveries.assigned', 'deliveries.manage'],
    '/settings-configuration': ['settings.manage'],
    '/invoice-generation': [
      'invoices.manage',
      'invoices.issue_order',
      'invoices.accounting.read',
    ],
  };

  Future<void> refreshRole() async {
    final auth = AuthService.instance;
    final currentId = auth.currentUser?.id;
    setRole(null);
    if (currentId == null) return;
    final role = await auth.getUserRole();
    final permissions = await auth.getEffectivePermissions();
    if (auth.currentUser?.id == currentId) {
      setRole(role, permissions: permissions);
    }
  }

  UserRole _parseRole(String? role) {
    switch (role) {
      case 'admin':
        return UserRole.admin;
      case 'sales_rep':
        return UserRole.salesRep;
      case 'warehouse_staff':
        return UserRole.warehouseStaff;
      case 'b2b_customer':
        return UserRole.customer;
      case 'comptable':
        return UserRole.comptable;
      case 'acheteur':
        return UserRole.acheteur;
      case 'delivery_agent':
        return UserRole.deliveryAgent;
      default:
        return UserRole.unknown;
    }
  }

  void setRole(String? roleStr, {Set<String> permissions = const {}}) {
    _permissions = Set.unmodifiable(permissions);
    _currentRole = _parseRole(roleStr);
  }

  bool canAccess(String route) {
    if (_permissions.isNotEmpty) {
      if (const [
        '/ai-assistant',
        '/operation-journal',
        '/notifications-screen',
        '/notifications-center',
      ].contains(route)) {
        return true;
      }
      final required = _routesByPermission[route];
      if (required != null) return required.any(hasPermission);
    }
    switch (_currentRole) {
      case UserRole.admin:
        return true;
      case UserRole.salesRep:
        return _salesRepRoutes.contains(route);
      case UserRole.warehouseStaff:
        return _warehouseRoutes.contains(route);
      case UserRole.customer:
        return _customerRoutes.contains(route);
      case UserRole.comptable:
        return _comptableRoutes.contains(route);
      case UserRole.acheteur:
        return _acheteurRoutes.contains(route);
      case UserRole.deliveryAgent:
        return _deliveryAgentRoutes.contains(route);
      case UserRole.unknown:
        return false;
    }
  }

  bool get canEditPrices => _permissions.isNotEmpty
      ? hasPermission('catalog.manage')
      : _currentRole == UserRole.admin;
  bool get canViewFinancials =>
      _currentRole == UserRole.admin || _currentRole == UserRole.comptable;
  bool get canViewProfitReports =>
      _currentRole == UserRole.admin || _currentRole == UserRole.comptable;
  bool get canViewStockReports =>
      _currentRole == UserRole.admin || _currentRole == UserRole.warehouseStaff;
  bool get canManageUsers => _currentRole == UserRole.admin;
  bool get canViewAllOrders =>
      _currentRole == UserRole.admin || _currentRole == UserRole.salesRep;
  bool get canCreateOrders =>
      _currentRole == UserRole.admin ||
      _currentRole == UserRole.salesRep ||
      _currentRole == UserRole.customer;
  bool get canApprovePurchases => _currentRole == UserRole.admin;
  bool get canApproveExpenses => hasPermission('finance.expenses.approve');
  bool get canPayExpenses =>
      hasPermission('finance.expenses.pay') ||
      hasPermission('finance.expenses.pay_site_cash');
  bool get canCreatePurchases => _currentRole == UserRole.acheteur;

  String getHomeRoute() {
    if (_permissions.isNotEmpty) {
      for (final route in [
        '/admin-dashboard',
        '/main-dashboard',
        '/restaurant-pos',
        '/restaurant-kds',
        if (hasPermission('purchases.manage')) '/purchases',
        '/inventory-management',
        '/delivery-tracking',
        '/customer-portal',
      ]) {
        if (canAccess(route)) return route;
      }
      return '/login-screen';
    }
    switch (_currentRole) {
      case UserRole.admin:
        return '/admin-dashboard';
      case UserRole.salesRep:
        return '/main-dashboard';
      case UserRole.warehouseStaff:
        return '/inventory-management';
      case UserRole.customer:
        return '/customer-portal';
      case UserRole.comptable:
        return '/main-dashboard';
      case UserRole.acheteur:
        return '/purchases';
      case UserRole.deliveryAgent:
        return '/delivery-tracking';
      case UserRole.unknown:
        return '/login-screen';
    }
  }

  static const _salesRepRoutes = {
    '/main-dashboard',
    '/product-catalog',
    '/product-detail',
    '/customer-management',
    '/sales-order-processing',
    '/invoice-generation',
    '/delivery-tracking',
    '/barcode-scanner',
    '/notifications-screen',
    '/notifications-center',
    '/settings-configuration',
    '/expenses',
  };

  static const _warehouseRoutes = {
    '/purchases',
    '/inventory-management',
    '/barcode-scanner',
    '/notifications-screen',
    '/notifications-center',
    '/settings-configuration',
    '/expenses',
  };

  static const _customerRoutes = {
    '/customer-portal',
    '/product-catalog',
    '/product-detail',
    '/sales-order-processing',
    '/invoice-generation',
    '/notifications-screen',
    '/documents-screen',
  };

  static const _comptableRoutes = {
    '/main-dashboard',
    '/product-catalog',
    '/product-detail',
    '/customer-management',
    '/sales-order-processing',
    '/invoice-generation',
    '/delivery-tracking',
    '/inventory-management',
    '/barcode-scanner',
    '/financial-dashboard',
    '/reports-analytics',
    '/purchases',
    '/notifications-screen',
    '/notifications-center',
    '/settings-configuration',
    '/expenses',
  };

  static const _acheteurRoutes = {
    '/purchases',
    '/product-catalog',
    '/product-detail',
    '/inventory-management',
    '/barcode-scanner',
    '/notifications-screen',
    '/notifications-center',
    '/settings-configuration',
    '/expenses',
  };

  static const _deliveryAgentRoutes = {
    '/delivery-tracking',
    '/notifications-screen',
    '/notifications-center',
    '/settings-configuration',
  };

  bool get canUseCashWorkspace =>
      hasPermission('sales.pos') &&
      hasPermission('finance.expenses.pay_site_cash');

  bool get usesCashierDashboard =>
      hasPermission('sales.pos') &&
      !hasPermission('finance.reports') &&
      !canApproveExpenses;

  List<BottomNavItem> getBottomNavItems() {
    if (usesCashierDashboard) {
      return [
        const BottomNavItem(
          icon: Icons.point_of_sale,
          label: 'Caisse',
          route: '/main-dashboard',
        ),
        for (final item in const [
          BottomNavItem(
            icon: Icons.shopping_cart_outlined,
            label: 'Ventes',
            route: '/sales-order-processing',
          ),
          BottomNavItem(
            icon: Icons.people_outline,
            label: 'Clients',
            route: '/customer-management',
          ),
          BottomNavItem(
            icon: Icons.warehouse_outlined,
            label: 'Stock',
            route: '/inventory-management',
          ),
        ])
          if (canAccess(item.route)) item,
      ];
    }
    switch (_currentRole) {
      case UserRole.admin:
        return [
          BottomNavItem(
            icon: Icons.dashboard,
            label: 'Dashboard',
            route: '/admin-dashboard',
          ),
          BottomNavItem(
            icon: Icons.inventory_2,
            label: 'Stock',
            route: '/inventory-management',
          ),
          BottomNavItem(
            icon: Icons.shopping_cart,
            label: 'Ventes',
            route: '/sales-order-processing',
          ),
          BottomNavItem(
            icon: Icons.shopping_bag,
            label: 'Achats',
            route: '/purchases',
          ),
          BottomNavItem(
            icon: Icons.receipt_long,
            label: 'Dépenses',
            route: '/expenses',
          ),
          BottomNavItem(
            icon: Icons.analytics,
            label: 'Rapports',
            route: '/reports-analytics',
          ),
        ];
      case UserRole.salesRep:
        return [
          BottomNavItem(
            icon: Icons.dashboard,
            label: 'Dashboard',
            route: '/main-dashboard',
          ),
          BottomNavItem(
            icon: Icons.shopping_cart,
            label: 'Ventes',
            route: '/sales-order-processing',
          ),
          BottomNavItem(
            icon: Icons.people,
            label: 'Clients',
            route: '/customer-management',
          ),
          BottomNavItem(
            icon: Icons.local_shipping,
            label: 'Livraisons',
            route: '/delivery-tracking',
          ),
        ];
      case UserRole.warehouseStaff:
        return [
          BottomNavItem(
            icon: Icons.inventory_2,
            label: 'Stock',
            route: '/inventory-management',
          ),
          BottomNavItem(
            icon: Icons.qr_code_scanner,
            label: 'Scanner',
            route: '/barcode-scanner',
          ),
        ];
      case UserRole.customer:
        return [
          BottomNavItem(
            icon: Icons.storefront,
            label: 'Catalogue',
            route: '/product-catalog',
          ),
          BottomNavItem(
            icon: Icons.shopping_bag,
            label: 'Commandes',
            route: '/customer-portal',
          ),
        ];
      case UserRole.comptable:
        return [
          BottomNavItem(
            icon: Icons.dashboard,
            label: 'Dashboard',
            route: '/main-dashboard',
          ),
          BottomNavItem(
            icon: Icons.inventory_2,
            label: 'Stock',
            route: '/inventory-management',
          ),
          BottomNavItem(
            icon: Icons.receipt_long,
            label: 'Dépenses',
            route: '/expenses',
          ),
          BottomNavItem(
            icon: Icons.shopping_bag,
            label: 'Achats',
            route: '/purchases',
          ),
          BottomNavItem(
            icon: Icons.analytics,
            label: 'Rapports',
            route: '/reports-analytics',
          ),
        ];
      case UserRole.acheteur:
        return [
          BottomNavItem(
            icon: Icons.shopping_bag,
            label: 'Achats',
            route: '/purchases',
          ),
          BottomNavItem(
            icon: Icons.storefront,
            label: 'Catalogue',
            route: '/product-catalog',
          ),
          BottomNavItem(
            icon: Icons.inventory_2,
            label: 'Stock',
            route: '/inventory-management',
          ),
        ];
      case UserRole.deliveryAgent:
        return [
          BottomNavItem(
            icon: Icons.local_shipping,
            label: 'Livraisons',
            route: '/delivery-tracking',
          ),
          BottomNavItem(
            icon: Icons.notifications,
            label: 'Alertes',
            route: '/notifications-center',
          ),
        ];
      case UserRole.unknown:
        return [];
    }
  }
}

class BottomNavItem {
  final IconData icon;
  final String label;
  final String route;
  const BottomNavItem({
    required this.icon,
    required this.label,
    required this.route,
  });
}
