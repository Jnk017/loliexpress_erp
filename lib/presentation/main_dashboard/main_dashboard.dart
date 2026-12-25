import '../stock_sessions/stock_sessions.dart';
import '../../widgets/approvals_hub.dart';
import '../vault_transfers/vault_transfers.dart';
import '../../widgets/management_overview.dart';
import '../admin_dashboard/widgets/b2b_support_inbox.dart';
import '../cash_sessions/cash_sessions.dart';
import 'dart:async';

import '../../widgets/master_change_workflow.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../widgets/forex_action.dart';
import '../../widgets/forex_review.dart';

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
  List<Map<String, dynamic>> _recentCashReceipts = [];
  Future<bool>? _cashAvailability;

  Future<void> _openCashSessions() async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const CashSessions()));
    if (mounted) await _refreshData();
  }

  bool get _cashierDashboard => RoleService.instance.usesCashierDashboard;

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

  Future<void> _loadCashierDashboard() async {
    final result =
        await Supabase.instance.client.rpc('get_cashier_dashboard') as Map;
    if (!mounted) return;
    final currencies = List<Map<String, dynamic>>.from(
      result['currencies'] as List,
    );
    setState(() {
      _kpiData = [
        for (final row in currencies) ...[
          {
            'title': 'Encaissements espèces · Aujourd’hui',
            'value': ReportFormat.money(
              row['received'] as num,
              row['currency'] as String,
            ),
            'change': ReportFormat.change(
              row['received'] as num,
              row['previous'] as num,
            ),
            'subtitle': 'Comparaison avec hier',
            'icon': 'payments',
          },
          {
            'title': 'Solde comptable de caisse',
            'value': ReportFormat.money(
              row['balance'] as num,
              row['currency'] as String,
            ),
            'subtitle': [
              if (row['reserved_balance'] case final num reserved)
                'Réservé · ${ReportFormat.money(reserved, row['currency'] as String)}',
              if (row['available_balance'] case final num available)
                'Disponible · ${ReportFormat.money(available, row['currency'] as String)}',
              'Fonds de caisse configuré · ${ReportFormat.money(row['opening'] as num, row['currency'] as String)}',
            ].join('\n'),
            'icon': 'account_balance_wallet',
          },
        ],
        {
          'title': 'Factures à encaisser',
          'value': '${result['invoices']}',
          'icon': 'receipt_long',
          'route': '/invoice-generation',
        },
        {
          'title': 'Opérations de change du jour',
          'value': '${result['forex']}',
          'icon': 'currency_exchange',
        },
      ];
      _recentCashReceipts = List<Map<String, dynamic>>.from(
        result['recent'] as List,
      );
      _isLoading = false;
      _isSyncing = false;
      _lastSyncTime = DateTime.now();
    });
  }

  Future<void> _loadDashboardData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      if (_cashierDashboard) {
        await _loadCashierDashboard();
        return;
      }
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
        roles.canApproveExpenses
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
              'route': '/sales-order-processing',
            },
          if (ordersAllowed)
            {
              'title': 'Commandes en attente',
              'value': '${orders['pending']}',
              'icon': 'pending_actions',
              'route': '/sales-order-processing',
            },
          if (stockAllowed)
            {
              'title': 'Stock faible',
              'value': '${stock['low_stock_count'] ?? 0}',
              'icon': 'inventory_2',
              'route': '/inventory-management',
            },
          if (expenses.isNotEmpty)
            {
              'title': 'Dépenses à approuver',
              'value': '${expenses['pending'] ?? 0}',
              'icon': 'receipt_long',
              'route': '/expenses',
            },
          if (purchases.isNotEmpty && roles.canAccess('/purchases'))
            {
              'title': 'Achats impayés',
              'value': '${purchases['unpaid'] ?? 0}',
              'icon': 'shopping_cart_checkout',
              'route': '/purchases',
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
              'value': ReportFormat.money(
                totals[currency] as num? ?? 0,
                currency,
              ),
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
      _salesEvolution = List<Map<String, dynamic>>.from(
        report['daily'] as List,
      );
      _lastSyncTime = DateTime.now();
      _isLoading = false;
      _isSyncing = false;
    });
  }

  Future<void> _refreshData() async {
    if ((_cashierDashboard || RoleService.instance.canUseCashWorkspace) &&
        mounted) {
      setState(() {
        _cashAvailability = CashSessions.canOperate();
      });
    }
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
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Erreur: ${e.toString()}')));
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
        title: _cashierDashboard ? 'Caisse' : 'Tableau de bord',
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
                builder: (_) => const MasterChangeReviewTile(),
              ),
            ),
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
              RoleWorkspacePanel(additionalCards: _managementCards()),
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
          SliverPadding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.spaceLarge,
            ),
            sliver: SliverToBoxAdapter(
              child: _cashierDashboard
                  ? _buildCashierActions(theme)
                  : RoleWorkspacePanel(additionalCards: _managementCards()),
            ),
          ),
          if (!_cashierDashboard && RoleService.instance.canUseCashWorkspace)
            SliverPadding(
              padding: const EdgeInsets.all(AppTheme.spaceLarge),
              sliver: SliverToBoxAdapter(
                child: _buildCashierActions(theme, title: 'Espace Caissier'),
              ),
            ),
          if (RoleService.instance.hasPermission('reports.site') ||
              (RoleService.instance.hasPermission('finance.reports') &&
                  RoleService.instance.hasPermission('finance.treasury')))
            const SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: AppTheme.spaceLarge),
              sliver: SliverToBoxAdapter(child: ManagementOverview()),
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
                if (!_cashierDashboard)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4.w),
                    child: TabBar(
                      controller: _tabController,
                      isScrollable: true,
                      labelColor: theme.colorScheme.primary,
                      unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                      indicatorColor: theme.colorScheme.primary,
                      tabs:
                          _visibleTabs.map((t) => Tab(text: t.label)).toList(),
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
            padding: const EdgeInsets.symmetric(
              horizontal: AppTheme.spaceLarge,
            ),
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
                      change: kpi['change'] as String? ?? '',
                      isPositive:
                          (kpi['change'] as String?)?.startsWith('+') ?? false,
                      icon: kpi['icon'],
                      onTap: kpi['route'] is String
                          ? () => Navigator.pushNamed(
                                context,
                                kpi['route'] as String,
                              )
                          : null,
                    ),
                ],
              ),
            ),
          ),
          if (_cashierDashboard)
            SliverPadding(
              padding: const EdgeInsets.all(AppTheme.spaceLarge),
              sliver: SliverToBoxAdapter(child: _buildRecentReceipts(theme)),
            ),
          if (_salesEvolution case final daily?)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              sliver: SliverToBoxAdapter(
                child: SalesPerformanceChart(daily: daily),
              ),
            ),
          SliverToBoxAdapter(
            child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom),
          ),
        ],
      ),
    );
  }

  List<Widget> _forexReviewCards() => [
        if (RoleService.instance.hasPermission('fx.requests.review') ||
            RoleService.instance.hasPermission('finance.fx_report'))
          WorkspaceActionCard(
            label: 'Demandes de change',
            icon: const Icon(Icons.fact_check_outlined),
            onPressed: () async {
              await openForexReview(
                context,
                readOnly:
                    !RoleService.instance.hasPermission('fx.requests.review'),
              );
              if (mounted) await _refreshData();
            },
          ),
      ];

  Future<void> _showSiteCashSummary() async {
    final cash = Supabase.instance.client.rpc('get_cashier_dashboard');
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Caisse du site'),
        content: FutureBuilder(
          future: cash,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Solde de caisse indisponible.');
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final data = snapshot.data as Map;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final row in data['currencies'] as List)
                  ListTile(
                    title: Text(
                      ReportFormat.money(
                        row['balance'] as num,
                        row['currency'] as String,
                      ),
                    ),
                    subtitle: Text([
                      'Solde comptable',
                      if (row['reserved_balance'] case final num reserved)
                        'Réservé · ${ReportFormat.money(reserved, row['currency'] as String)}',
                      if (row['available_balance'] case final num available)
                        'Disponible · ${ReportFormat.money(available, row['currency'] as String)}',
                    ].join('\n')),
                  ),
              ],
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  List<Widget> _managementCards() => [
        const ApprovalsWorkspaceCard(),
        const VaultAccessButton(labeled: true),
        if (RoleService.instance.hasPermission('finance.reports'))
          WorkspaceActionCard(
            label: 'Sessions de caisse · tous les sites',
            icon: const Icon(Icons.point_of_sale_outlined),
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                  builder: (_) => const CashSessions(allSites: true)),
            ),
          ),
        if (RoleService.instance.hasPermission('finance.reports'))
          WorkspaceActionCard(
            label: 'Sessions de stock · tous les sites',
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => const StockSessions(allSites: true),
              ),
            ),
          ),
        if (RoleService.instance
                .hasPermission('finance.expenses.pay_site_cash') &&
            RoleService.instance.canApproveExpenses &&
            !RoleService.instance.hasPermission('finance.reports'))
          WorkspaceActionCard(
            label: 'Caisse du site',
            icon: const Icon(Icons.point_of_sale),
            onPressed: _showSiteCashSummary,
          ),
        for (final (permission, route, label, icon) in const [
          ('audit.read', '/audit-log', 'Audit', Icons.history_outlined),
          (
            'settings.manage',
            '/settings-configuration',
            'Paramètres',
            Icons.settings_outlined,
          ),
        ])
          if (RoleService.instance.hasPermission(permission))
            WorkspaceActionCard(
              label: label,
              icon: Icon(icon),
              onPressed: () => Navigator.pushNamed(context, route),
            ),
        if (MasterChanges.canReview)
          const MasterChangeReviewTile(workspace: true),
        if (RoleService.instance.hasPermission('support.manage'))
          const B2bSupportInboxAction(),
      ];

  Widget _buildCashierActions(
    ThemeData theme, {
    String title = 'Espace de travail',
  }) {
    return FutureBuilder<bool>(
      future: _cashAvailability ??= CashSessions.canOperate(),
      builder: (context, snapshot) => _cashierWorkspace(
        theme,
        snapshot.data == true && !snapshot.hasError,
        title,
      ),
    );
  }

  Widget _cashierWorkspace(ThemeData theme, bool cashOpen, String title) {
    final roles = RoleService.instance;
    const actions = [
      (
        'Nouvelle vente',
        '/sales-order-processing',
        Icons.shopping_cart_outlined,
      ),
      (
        'Factures et encaissements',
        '/invoice-generation',
        Icons.receipt_long_outlined,
      ),
      ('Clients', '/customer-management', Icons.people_outline),
      ('Catalogue', '/product-catalog', Icons.list_alt_outlined),
      ('Demander une dépense', '/expenses', Icons.payments_outlined),
      ('Stock', '/inventory-management', Icons.warehouse_outlined),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (!cashOpen)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'Ouvrez la caisse et attendez l’approbation du Comptable pour encaisser ou décaisser.',
            ),
          ),
        ResponsiveCardGrid(
          children: [
            const ApprovalsWorkspaceCard(),
            WorkspaceActionCard(
              label: 'Sessions de caisse',
              icon: const Icon(Icons.lock_clock_outlined),
              onPressed: _openCashSessions,
            ),
            for (final (title, route, icon) in actions)
              if (roles.canAccess(route))
                WorkspaceActionCard(
                  label: title,
                  icon: Icon(icon),
                  onPressed: !cashOpen &&
                          (route == '/sales-order-processing' ||
                              route == '/invoice-generation')
                      ? _openCashSessions
                      : () => Navigator.pushNamed(context, route),
                ),
            ..._forexReviewCards(),
            if (roles.hasPermission('fx.counter'))
              WorkspaceActionCard(
                label: 'Change et billetage',
                icon: const Icon(Icons.currency_exchange),
                onPressed: !cashOpen
                    ? null
                    : () async {
                        if (await showCashExchangeDialog(context) == true &&
                            mounted) {
                          await _refreshData();
                        }
                      },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildRecentReceipts(ThemeData theme) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Derniers encaissements espèces',
            style: theme.textTheme.titleMedium,
          ),
          if (_recentCashReceipts.isEmpty)
            const ListTile(
              title: Text('Aucun encaissement enregistré sur ce site.'),
            ),
          for (final row in _recentCashReceipts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(row['name'] as String),
              subtitle: Text(ReportFormat.date(row['created_at'])),
              trailing: Text(
                ReportFormat.money(
                    row['amount'] as num, row['currency'] as String),
              ),
            ),
        ],
      );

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
