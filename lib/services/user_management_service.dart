import 'package:supabase_flutter/supabase_flutter.dart';

import 'supabase_service.dart';

List<String> assignedUserRoles(Map<String, dynamic> user) {
  final assignments = user['user_roles'];
  if (assignments is List) {
    return {
      for (final row in assignments)
        if (row is Map && row['role_code'] is String)
          row['role_code'] as String,
    }.toList();
  }
  return [
    if (user['role'] case final String legacy when legacy.isNotEmpty) legacy
  ];
}

List<String> assignedUserWarehouses(Map<String, dynamic> user) {
  final memberships = user['user_warehouses'];
  if (memberships is List) {
    return {
      for (final row in memberships)
        if (row is Map && row['warehouse_id'] is String)
          row['warehouse_id'] as String,
    }.toList();
  }
  return [if (user['warehouse_id'] case final String site) site];
}

enum UserSiteScope { global, multiple, single, none }

UserSiteScope userSiteScope(Set<String> roles) {
  if (roles.any({'admin', 'manager', 'comptable'}.contains)) {
    return UserSiteScope.global;
  }
  if (roles.isEmpty) return UserSiteScope.none;
  if (roles.contains('sales_rep') &&
      !roles.any({'site_manager', 'cashier', 'warehouse_staff', 'b2b_customer'}
          .contains)) {
    return UserSiteScope.multiple;
  }
  return UserSiteScope.single;
}

class UserManagementService {
  final SupabaseClient _supabase = Supabase.instance.client;

  // Get all users from user_profiles
  Future<List<Map<String, dynamic>>> getAllUsers() async {
    try {
      final response = await _supabase
          .from('user_profiles')
          .select('*, user_roles(role_code), user_warehouses(warehouse_id)')
          .order('created_at', ascending: false);

      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Failed to fetch users: $e');
    }
  }

  // Get user statistics
  Future<Map<String, dynamic>> getUserStatistics() async {
    try {
      final users = await getAllUsers();

      final activeUsers = users.where((u) => u['is_active'] == true).length;
      final counts = <String, int>{};
      for (final user in users) {
        for (final role in assignedUserRoles(user)) {
          counts.update(role, (count) => count + 1, ifAbsent: () => 1);
        }
      }

      return {
        'total_users': users.length,
        'active_users': activeUsers,
        for (final member in counts.entries)
          '${member.key}_count': member.value,
      };
    } catch (e) {
      throw Exception('Failed to fetch statistics: $e');
    }
  }

  // Provision a user through the privileged Edge Function.
  Future<void> createUser({
    required String email,
    required String fullName,
    required List<String> roles,
    required List<String> warehouseIds,
    String? phone,
    String? companyName,
    String? temporaryPassword,
    String? employeeId,
  }) async {
    try {
      final response = await _supabase.functions.invoke('create_user', body: {
        'email': email,
        'full_name': fullName,
        'roles': roles,
        'warehouse_ids': warehouseIds,
        'phone': phone,
        'company_name': companyName,
        if (temporaryPassword != null) 'temporary_password': temporaryPassword,
        if (employeeId != null) 'employee_id': employeeId,
      });
      if (response.status >= 400) {
        throw StateError('Création non confirmée');
      }
    } catch (e) {
      throw StateError('Création non confirmée');
    }
  }

  Future<
      ({
        List<Map<String, dynamic>> roles,
        List<Map<String, dynamic>> warehouses,
      })> getUserEditorOptions() async {
    final (roles, warehouses) = await (
      _supabase.from('roles').select('code,label,legacy_role').order('label'),
      _supabase
          .from('warehouse_locations')
          .select('id,name')
          .eq('is_active', true)
          .order('name'),
    ).wait;
    if (roles.isEmpty) throw StateError('Catalogue des rôles indisponible.');
    return (roles: roles, warehouses: warehouses);
  }

  Future<void> updateUser({
    required String userId,
    required String fullName,
    required List<String> roles,
    required String? primaryRole,
    required List<String> warehouseIds,
    String? phone,
    String? companyName,
  }) async {
    await _supabase.rpc('admin_update_user_access', params: {
      'p_user_id': userId,
      'p_full_name': fullName,
      'p_primary_role': primaryRole,
      'p_roles': roles,
      'p_warehouse_ids': warehouseIds,
      'p_phone': phone,
      'p_company_name': companyName,
    });
  }

  // Update user status (active/inactive)
  Future<void> updateUserStatus(String userId, bool isActive) async {
    try {
      await _supabase.from('user_profiles').update({
        'is_active': isActive,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', userId);
    } catch (e) {
      throw Exception('Failed to update user status: $e');
    }
  }

  // Send password reset email
  Future<void> sendPasswordResetEmail(String email) async {
    final redirect = SupabaseService.usesAndroidCallback
        ? SupabaseService.androidAuthCallback
        : SupabaseService.webAuthCallback;
    if (redirect.isEmpty) throw StateError('Adresse de retour non configurée');
    // The recipient opens the link on their own device, which has no PKCE verifier
    // generated by the administrator's device.
    final client = SupabaseClient(
      SupabaseService.supabaseUrl,
      SupabaseService.supabaseAnonKey,
      authOptions: const AuthClientOptions(authFlowType: AuthFlowType.implicit),
    );
    try {
      await client.auth.resetPasswordForEmail(email, redirectTo: redirect);
    } finally {
      await client.dispose();
    }
  }

  // Get users by role
  Future<List<Map<String, dynamic>>> getUsersByRole(String role) async {
    try {
      final response = await _supabase
          .from('user_profiles')
          .select()
          .eq('role', role)
          .order('created_at', ascending: false);

      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Failed to fetch users by role: $e');
    }
  }

  // Get customers assigned to a sales representative
  Future<List<Map<String, dynamic>>> getCustomersByCommercial(
    String commercialId,
  ) async {
    try {
      final response = await _supabase
          .from('customers')
          .select('*, user_profiles!customers_user_id_fkey(*)')
          .eq('commercial_id', commercialId)
          .order('created_at', ascending: false);

      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Failed to fetch customers: $e');
    }
  }

  // Assign customer to commercial
  Future<void> assignCustomerToCommercial(
    String customerId,
    String commercialId,
  ) async {
    try {
      await _supabase.from('customers').update({
        'commercial_id': commercialId,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', customerId);
    } catch (e) {
      throw Exception('Failed to assign customer: $e');
    }
  }
}
