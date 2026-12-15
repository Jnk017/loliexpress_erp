import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/screen_state_view.dart';
import 'user_role_visuals.dart';

import '../../../services/user_management_service.dart';
import './create_user_dialog.dart';
import './edit_user_dialog.dart';
import './user_card_widget.dart';

class UserListWidget extends StatefulWidget {
  final VoidCallback onRefresh;

  const UserListWidget({
    super.key,
    required this.onRefresh,
  });

  @override
  State<UserListWidget> createState() => _UserListWidgetState();
}

class _UserListWidgetState extends State<UserListWidget> {
  final UserManagementService _userService = UserManagementService();
  final TextEditingController _searchController = TextEditingController();
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _filteredUsers = [];
  bool _isLoading = true;
  String? _selectedRole;

  @override
  void initState() {
    super.initState();
    _loadUsers();
  }

  Future<void> _loadUsers() async {
    setState(() => _isLoading = true);
    try {
      final users = await _userService.getAllUsers();
      if (!mounted) return;
      setState(() {
        _users = users;
        _filteredUsers = _matchingUsers(_searchController.text);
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

  List<Map<String, dynamic>> _matchingUsers(String query) {
    final text = query.trim().toLowerCase();
    return _users.where((user) {
      final name = user['full_name']?.toString().toLowerCase() ?? '';
      final email = user['email']?.toString().toLowerCase() ?? '';
      final roles = assignedUserRoles(user);
      return (name.contains(text) || email.contains(text)) &&
          (_selectedRole == null || roles.contains(_selectedRole));
    }).toList();
  }

  void _filterByRole(String? role) {
    setState(() {
      _selectedRole = role;
      _filteredUsers = _matchingUsers(_searchController.text);
    });
  }

  Future<void> _editUser(Map<String, dynamic> user) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => EditUserDialog(user: user),
    );
    if (mounted && result == true) {
      await _loadUsers();
      if (mounted) widget.onRefresh();
    }
  }

  Future<void> _createUser() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => const CreateUserDialog(),
    );
    if (mounted && result == true) {
      await _loadUsers();
      if (mounted) widget.onRefresh();
    }
  }

  Future<void> _toggleUserStatus(Map<String, dynamic> user) async {
    final activate = user['is_active'] == false;
    try {
      await _userService.updateUserStatus(
        user['id'],
        activate,
      );
      await _loadUsers();
      if (mounted) widget.onRefresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              activate ? 'Compte activé.' : 'Compte désactivé.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Impossible de terminer l’opération. Réessayez.')),
        );
      }
    }
  }

  Future<void> _resetPassword(Map<String, dynamic> user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Réinitialiser le mot de passe'),
        content: Text(
          'Envoyer un lien de réinitialisation à ${user['email']} ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Envoyer'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await _userService.sendPasswordResetEmail(user['email']);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Lien de réinitialisation envoyé.'),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content:
                    Text('Impossible de terminer l’opération. Réessayez.')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const selectedColor = AppTheme.loliexpressRed;
    final neutral = colors.surfaceContainerLow;
    return Column(
      children: [
        ColoredBox(
          color: colors.surface,
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.spaceLarge),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.loliexpressRed,
                      foregroundColor: AppTheme.loliexpressWhite,
                      shape: const StadiumBorder(),
                    ),
                    onPressed: _createUser,
                    icon: const Icon(Icons.person_add_outlined, size: 18),
                    label: const Text('Créer un utilisateur'),
                  ),
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                TextField(
                  controller: _searchController,
                  onChanged: (query) =>
                      setState(() => _filteredUsers = _matchingUsers(query)),
                  decoration: const InputDecoration(
                    hintText: 'Rechercher par nom ou e-mail',
                    prefixIcon: Icon(Icons.search),
                  ),
                ),
                const SizedBox(height: AppTheme.spaceSmall),
                Wrap(
                  spacing: AppTheme.spaceSmall,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('Tous'),
                      selected: _selectedRole == null,
                      showCheckmark: false,
                      selectedColor: selectedColor,
                      backgroundColor: neutral,
                      labelStyle: TextStyle(
                        color: _selectedRole == null
                            ? Colors.white
                            : colors.onSurface,
                      ),
                      side: BorderSide.none,
                      shape: const StadiumBorder(),
                      onSelected: (_) => _filterByRole(null),
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'Filtrer par rôle',
                      initialValue: _selectedRole,
                      onSelected: _filterByRole,
                      itemBuilder: (_) => [
                        for (final entry in userRoleVisuals.entries)
                          PopupMenuItem(
                              value: entry.key, child: Text(entry.value.$1)),
                      ],
                      child: Chip(
                        backgroundColor:
                            _selectedRole == null ? neutral : selectedColor,
                        side: BorderSide.none,
                        shape: const StadiumBorder(),
                        label: Text(_selectedRole == null
                            ? 'Rôle'
                            : userRoleLabel(_selectedRole!)),
                        labelStyle: TextStyle(
                            color: _selectedRole == null
                                ? colors.onSurface
                                : Colors.white),
                        avatar: Icon(Icons.expand_more,
                            size: 18,
                            color: _selectedRole == null
                                ? colors.onSurface
                                : Colors.white),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _loadUsers,
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.all(AppTheme.spaceLarge),
                    itemCount:
                        _filteredUsers.isEmpty ? 1 : _filteredUsers.length,
                    itemBuilder: (context, index) {
                      if (_filteredUsers.isEmpty) {
                        return const ScreenStateView(
                          icon: Icons.people_outline,
                          message:
                              'Aucun utilisateur ne correspond à ces critères.',
                        );
                      }
                      final user = _filteredUsers[index];
                      return UserCardWidget(
                        key: ValueKey(user['id']),
                        user: user,
                        onEdit: () => _editUser(user),
                        onToggleStatus: () => _toggleUserStatus(user),
                        onResetPassword: () => _resetPassword(user),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }
}
