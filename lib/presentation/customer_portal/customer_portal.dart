import '../../widgets/operation_journal_action.dart';
import '../../widgets/session_account_action.dart';
import 'package:flutter/material.dart';
import 'package:sizer/sizer.dart';

import '../../core/app_export.dart';
import './widgets/account_tab_widget.dart';
import './widgets/documents_tab_widget.dart';
import './widgets/orders_tab_widget.dart';
import './widgets/support_tab_widget.dart';

/// Customer Portal Screen
/// Provides secure B2B customer access for order placement, document viewing, and account management
class CustomerPortal extends StatefulWidget {
  const CustomerPortal({super.key});

  @override
  State<CustomerPortal> createState() => _CustomerPortalState();
}

class _CustomerPortalState extends State<CustomerPortal>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  int _currentTabIndex = 0;

  final List<Map<String, dynamic>> _tabs = [
    {'icon': 'shopping_bag', 'label': 'Commandes'},
    {'icon': 'description', 'label': 'Documents'},
    {'icon': 'account_circle', 'label': 'Compte'},
    {'icon': 'support_agent', 'label': 'Support'},
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabs.length, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) {
        setState(() {
          _currentTabIndex = _tabController.index;
        });
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.colorScheme.surface,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Portail Client',
              style: theme.textTheme.titleLarge?.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              'Loliexpress Distribution',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.inventory_2_outlined),
            tooltip: 'Catalogue',
            onPressed: () => Navigator.pushNamed(context, '/product-catalog'),
          ),
          const OperationJournalAction(),
          const SessionAccountAction(),
          IconButton(
            icon: CustomIconWidget(
              iconName: 'notifications',
              color: theme.colorScheme.onSurface,
              size: 24,
            ),
            onPressed: () =>
                Navigator.pushNamed(context, AppRoutes.notificationsScreen),
            tooltip: 'Notifications',
          ),
          SizedBox(width: 2.w),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(6.h),
          child: Container(
            color: theme.colorScheme.surface,
            child: TabBar(
              controller: _tabController,
              indicatorColor: AppTheme.loliexpressRed,
              indicatorWeight: 3,
              labelColor: theme.colorScheme.onSurface,
              unselectedLabelColor:
                  theme.colorScheme.onSurface.withValues(alpha: 0.6),
              labelStyle: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
              unselectedLabelStyle: theme.textTheme.labelMedium,
              tabs: _tabs.map((tab) {
                return Tab(
                  icon: CustomIconWidget(
                    iconName: tab['icon'],
                    color: _currentTabIndex == _tabs.indexOf(tab)
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    size: 20,
                  ),
                  text: tab['label'],
                );
              }).toList(),
            ),
          ),
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: const [
          OrdersTabWidget(),
          DocumentsTabWidget(),
          AccountTabWidget(),
          SupportTabWidget(),
        ],
      ),
    );
  }
}
