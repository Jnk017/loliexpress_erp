import 'package:flutter/material.dart';

import '../../services/user_management_service.dart';
import './widgets/role_management_widget.dart';
import './widgets/user_list_widget.dart';
import './widgets/user_stats_widget.dart';

class UserRoleManagementScreen extends StatefulWidget {
  const UserRoleManagementScreen({super.key});

  @override
  State<UserRoleManagementScreen> createState() =>
      _UserRoleManagementScreenState();
}

class _UserRoleManagementScreenState extends State<UserRoleManagementScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final UserManagementService _userService = UserManagementService();
  bool _isLoading = true;
  Map<String, dynamic> _statistics = {};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadStatistics();
  }

  Future<void> _loadStatistics() async {
    try {
      final stats = await _userService.getUserStatistics();
      if (!mounted) return;
      setState(() {
        _statistics = stats;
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

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Utilisateurs et rôles'),
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorColor: colors.primary,
          labelColor: colors.primary,
          unselectedLabelColor: colors.onSurfaceVariant,
          labelStyle: theme.textTheme.titleSmall,
          tabs: const [
            Tab(text: 'Utilisateurs'),
            Tab(text: 'Rôles'),
            Tab(text: 'Statistiques'),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabController,
              children: [
                UserListWidget(onRefresh: _loadStatistics),
                RoleManagementWidget(onRefresh: _loadStatistics),
                UserStatsWidget(statistics: _statistics),
              ],
            ),
    );
  }
}
