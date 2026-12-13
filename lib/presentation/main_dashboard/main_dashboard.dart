import 'dart:async';

import '../../widgets/master_change_workflow.dart';
import 'package:flutter/material.dart';

import '../../widgets/responsive_card_grid.dart';
import '../../widgets/workspace_action_card.dart';

import '../../widgets/screen_state_view.dart';
import 'package:sizer/sizer.dart';

import '../../core/app_export.dart';
import '../../services/auth_service.dart';
import '../../models/report_format.dart';
import '../../services/expense_service.dart';
import '../../services/inventory_service.dart';
import '../../services/order_service.dart';
import '../../services/purchase_service.dart';
import '../../services/role_service.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_bottom_bar.dart';
import './widgets/kpi_card_widget.dart';
import '../../widgets/role_workspace_panel.dart';
import './widgets/sync_status_widget.dart';
import './widgets/sales_performance_chart.dart';

class MainDashboard extends StatefulWidget {
  const MainDashboard({super.key});

  @override
  State<MainDashboard> createState() => _MainDashboardState();
}

class _MainDashboardState extends State<MainDashboard>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _isSyncing = false;
  bool _isLoading = true;
  String? _error;
  DateTime _lastSyncTime = DateTime.now();
  final ScrollController _scrollController = ScrollController();
  Timer? _refreshTimer;

  List<Map<String, dynamic>> _kpiData = [];
  List<Map<String, dynamic>>? _salesEvolution;
  bool get _salesRepDashboard =>
      RoleService.instance.hasPermission('orders.assigned') &&
      !RoleService.instance.hasPermission('sales.backoffice');

  List<_TabInfo> get _visibleTabs => [
        const _TabInfo(label: 'Tableau de bord', route: '/main-dashboard'),
        for (final tab in const [
          _TabInfo(label: 'Inventaire', route: '/inventory-management'),
          _TabInfo(label: 'Ventes', route: '/sales-order-processing'),
          _TabInfo(label: 'Clients', route: '/customer-management'),
          _TabInfo(label: 'Rapports', route: '/reports-analytics'),
        ])
          if (RoleService.instance.canAccess(tab.route)) tab,
      ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _visibleTabs.length, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) {
        _handleTabChange(_tabController.index);
      }
    });
    _loadDashboardData();
    _refreshTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (mounted && !_isLoading) _refreshData();
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _tabController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _handleTabChange(int index) {
    final tabs = _visibleTabs;
    if (index != 0 && index < tabs.length) {
      Navigator.pushReplacementNamed(context, tabs[index].route);
    }
  }

  Future<void> _loadDashboardData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      if (_salesRepDashboard) {
        await _loadSalesRepDashboard();
        return;
      }
      final roles = RoleService.instance;
      final ordersAllowed = roles.canAccess('/sales-order-processing');
      final stockAllowed = roles.canAccess('/inventory-management');
      final (orders, stock, expenses, purchases) = await (
        ordersAllowed
            ? OrderService.instance.getOrderStats()
            : Future.value(<String, dynamic>{}),
        stockAllowed
            ? InventoryService.instance.getStockSummary()
            : Future.value(<String, dynamic>{}),
        roles.canApproveExpenses || roles.canPayExpenses
            ? ExpenseService.instance.getExpenseStats()
            : Future.value(<String, dynamic>{}),
        roles.hasPermission('purchases.manage') ||
                roles.hasPermission('purchases.settle')
            ? PurchaseService.instance.getPurchaseStats()
            : Future.value(<String, dynamic>{}),
      ).wait;
      if (!mounted) return;
      final totals = orders['totals_by_currency'] as Map<String, num>? ?? {};
      setState(() {
        _kpiData = [
          for (final total in totals.entries)
            {
              'title': 'Commandes · ${total.key}',
              'value': ReportFormat.money(total.value, total.key),
              'icon': 'trending_up',
              'route': '/sales-order-processing'
            },
          if (ordersAllowed)
            {
              'title': 'Commandes en attente',
              'value': '${orders['pending']}',
              'icon': 'pending_actions',
              'route': '/sales-order-processing'
            },
          if (stockAllowed)
            {
              'title': 'Stock faible',
              'value': '${stock['low_stock_count'] ?? 0}',
              'icon': 'inventory_2',
              'route': '/inventory-management'
            },
          if (expenses.isNotEmpty)
            {
              'title': 'Dépenses à approuver',
              'value': '${expenses['pending'] ?? 0}',
              'icon': 'receipt_long',
              'route': '/expenses'
            },
          if (purchases.isNotEmpty && roles.canAccess('/purchases'))
            {
              'title': 'Achats impayés',
              'value': '${purchases['unpaid'] ?? 0}',
              'icon': 'shopping_cart_checkout',
              'route': '/purchases'
            },
        ];
        _isLoading = false;
        _isSyncing = false;
        _lastSyncTime = DateTime.now();
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _isSyncing = false;
        _error = 'Le tableau de bord n’a pas pu être chargé.';
      });
    }
  }

  Future<void> _loadSalesRepDashboard() async {
    final report = await OrderService.instance.getSalesRepPerformance();
    if (!mounted) return;
    final totals = Map<String, dynamic>.from(report['totals'] as Map);
    setState(() {
      _kpiData = [
        for (final currency in ['CDF', 'USD'])
          if (currency == 'CDF' || totals.containsKey(currency))
            {
              'title': 'Chiffre d’affaires du mois · $currency',
              'value':
                  ReportFormat.money(totals[currency] as num? ?? 0, currency),
              'subtitle': 'Commandes livrées',
              'icon': 'trending_up',
              'route': '/sales-order-processing',
            },
        {
          'title': 'Clients actifs',
          'value': '${report['active_customers']}',
          'subtitle': 'Dans votre portefeuille',
          'icon': 'people',
          'route': '/customer-management',
        },
        {
          'title': 'Commandes en attente',
          'value': '${report['pending_orders']}',
          'icon': 'pending_actions',
          'route': '/sales-order-processing',
        },
      ];
      _salesEvolution =
          List<Map<String, dynamic>>.from(report['daily'] as List);
      _lastSyncTime = DateTime.now();
      _isLoading = false;
      _isSyncing = false;
    });
  }

  Future<void> _refreshData() async {
    setState(() => _isSyncing = true);
    await _loadDashboardData();
  }

  Future<void> _handleLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Déconnexion'),
        content: const Text('Voulez-vous vraiment vous déconnecter ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Déconnexion'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      try {
        await AuthService.instance.signOut();
        if (mounted) {
          Navigator.pushReplacementNamed(context, AppRoutes.login);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Erreur: ${e.toString()}')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: CustomAppBar(
        title: 'Tableau de bord',
        root: true,
        variant: CustomAppBarVariant.sync,
        showSyncStatus: false,
        isSyncing: _isSyncing,
        lastSyncTime: _lastSyncTime,
        actions: [
          if (MasterChanges.canReview)
            IconButton(
                icon: const Icon(Icons.fact_check_outlined),
                tooltip: 'Demandes de modification',
                onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    builder: (_) => const MasterChangeReviewTile())),
          IconButton(
            icon: CustomIconWidget(
              iconName: 'notifications',
              color: theme.colorScheme.onSurface,
              size: 24,
            ),
            onPressed: () {
              Navigator.pushNamed(context, AppRoutes.notificationsCenter);
            },
          ),
          IconButton(
            icon: CustomIconWidget(
              iconName: 'refresh',
              color: theme.colorScheme.onSurface,
              size: 24,
            ),
            onPressed: _refreshData,
          ),
          IconButton(
            icon: CustomIconWidget(
              iconName: 'logout',
              color: theme.colorScheme.onSurface,
              size: 24,
            ),
            onPressed: _handleLogout,
          ),
        ],
      ),
      body: _buildBody(theme),
      bottomNavigationBar: const CustomBottomBar(currentIndex: 0),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isLoading && _kpiData.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null && _kpiData.isEmpty) {
      return SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.all(4.w),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const RoleWorkspacePanel(),
              ScreenStateView.error(
                message: 'Le tableau de bord n’a pas pu être chargé.',
                onAction: _refreshData,
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _refreshData,
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          const SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: AppTheme.spaceLarge),
            sliver: SliverToBoxAdapter(child: RoleWorkspacePanel()),
          ),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SyncStatusWidget(
                  isSyncing: _isSyncing,
                  lastSyncTime: _lastSyncTime,
                ),
                SizedBox(height: 2.h),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4.w),
                  child: TabBar(
                    controller: _tabController,
                    isScrollable: true,
                    labelColor: theme.colorScheme.primary,
                    unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                    indicatorColor: theme.colorScheme.primary,
                    tabs: _visibleTabs.map((t) => Tab(text: t.label)).toList(),
                  ),
                ),
                SizedBox(height: 2.h),
                if (RoleService.instance.currentRole == UserRole.admin) ...[
                  _buildAdministrationSection(theme),
                  SizedBox(height: 2.h),
                ],
              ],
            ),
          ),
          SliverPadding(
            padding:
                const EdgeInsets.symmetric(horizontal: AppTheme.spaceLarge),
            sliver: SliverToBoxAdapter(
              child: ResponsiveCardGrid(
                minColumnWidth: 154,
                children: [
                  for (final kpi in _kpiData)
                    KpiCardWidget(
                      title: kpi['title'],
                      value: kpi['value'],
                      currency: kpi['currency'],
                      subtitle: kpi['subtitle'],
                      change: '',
                      isPositive: true,
                      icon: kpi['icon'],
                      onTap: () => Navigator.pushNamed(context, kpi['route']),
                    ),
                ],
              ),
            ),
          ),
          if (_salesEvolution case final daily?)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              sliver: SliverToBoxAdapter(
                  child: SalesPerformanceChart(daily: daily)),
            ),
          SliverToBoxAdapter(
            child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom),
          ),
        ],
      ),
    );
  }

  Widget _buildAdministrationSection(ThemeData theme) {
    final items = [
      _AdminItem('Rapports administrateur', 'dashboard', '/admin-dashboard'),
      _AdminItem('Mariel', 'auto_awesome', '/ai-assistant'),
      _AdminItem('Audit', 'history', '/audit-log'),
      _AdminItem('Sécurité', 'security', '/security-dashboard'),
      _AdminItem('Alertes', 'warning', '/security-alert-center'),
      _AdminItem('Automatisations', 'rule', '/automation-rules-manager'),
      _AdminItem('Incidents', 'report_problem', '/incident-management-center'),
      _AdminItem('Utilisateurs', 'manage_accounts', '/user-role-management'),
    ];

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 4.w),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Administration',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: 1.h),
          ResponsiveCardGrid(
            children: [
              for (final item in items)
                WorkspaceActionCard(
                  icon: CustomIconWidget(
                    iconName: item.icon,
                    color: theme.colorScheme.primary,
                    size: 22,
                  ),
                  label: item.label,
                  onPressed: () => Navigator.pushNamed(context, item.route),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TabInfo {
  final String label;
  final String route;
  const _TabInfo({required this.label, required this.route});
}

class _AdminItem {
  final String label;
  final String icon;
  final String route;
  const _AdminItem(this.label, this.icon, this.route);
}
