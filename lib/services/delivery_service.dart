import 'package:supabase_flutter/supabase_flutter.dart';

class DeliveryService {
  static DeliveryService? _instance;
  static DeliveryService get instance => _instance ??= DeliveryService._();
  DeliveryService._() : _injectedClient = null;
  DeliveryService({SupabaseClient? client}) : _injectedClient = client;

  final SupabaseClient? _injectedClient;
  SupabaseClient get _client => _injectedClient ?? Supabase.instance.client;

  Future<List<Map<String, dynamic>>> getDeliveries({
    String? status,
    String? routeId,
    int limit = 100,
  }) async {
    final rows = await _client.rpc('list_scoped_delivery_missions', params: {
      'p_status': status,
      'p_route_id': routeId,
      'p_limit': limit,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<Map<String, dynamic>> cashTotals() async {
    final result = await _client.rpc('delivery_cash_totals');
    return Map<String, dynamic>.from(result as Map);
  }

  Future<void> reportIssue(String id, String description) async {
    await _client.rpc('report_delivery_incident', params: {
      'p_delivery_id': id,
      'p_description': description,
    });
  }

  Future<List<Map<String, dynamic>>> getRoutes() async {
    try {
      final response = await _client
          .from('delivery_routes')
          .select('*')
          .order('route_date', ascending: false);
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur lors du chargement des tournées: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getActiveDrivers(
      String warehouseId) async {
    final rows = await _client
        .rpc('list_delivery_drivers', params: {'p_warehouse_id': warehouseId});
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<void> planOrderDelivery({
    required String orderId,
    required String driverId,
    required String warehouseId,
    required String address,
    required String routeDate,
  }) async {
    await _client.rpc('plan_order_delivery', params: {
      'p_order_id': orderId,
      'p_driver_id': driverId,
      'p_warehouse_id': warehouseId,
      'p_address': address,
      'p_route_date': routeDate,
    });
  }

  Future<void> assignDeliveryWarehouse(
      String deliveryId, String warehouseId) async {
    await _client.rpc('assign_delivery_warehouse', params: {
      'p_delivery_id': deliveryId,
      'p_warehouse_id': warehouseId,
    });
  }

  Future<bool> canAssignDeliveryWarehouse() async {
    final role = await getActiveRole();
    return const ['admin', 'warehouse_staff'].contains(role);
  }

  Future<String?> getActiveRole() async {
    final id = _client.auth.currentUser?.id;
    if (id == null) return null;
    final profile = await _client
        .from('user_profiles')
        .select('role,is_active,must_change_password')
        .eq('id', id)
        .maybeSingle();
    if (profile == null ||
        profile['is_active'] != true ||
        profile['must_change_password'] != false) {
      return null;
    }
    return profile['role'] as String?;
  }

  Future<List<Map<String, dynamic>>> getActiveWarehouses({
    String stockPurpose = 'resale',
  }) async {
    final accessible = await _client.rpc('list_accessible_warehouses') as List;
    final ids = [for (final row in accessible) row['id'] as String];
    if (ids.isEmpty) return [];
    return _client
        .from('warehouse_locations')
        .select('id,name')
        .inFilter('id', ids)
        .eq('stock_purpose', stockPurpose)
        .order('name');
  }

  Future<List<Map<String, dynamic>>> getReturnLines(String orderNumber) async {
    final result = await _client.rpc('get_customer_return_lines', params: {
      'p_order_number': orderNumber,
    });
    return List<Map<String, dynamic>>.from(result as List);
  }

  Future<void> inspectCustomerReturn({
    required String orderItemId,
    required int returnedQuantity,
    required int sellableQuantity,
    required String inspectionNote,
    required String requestId,
  }) async {
    await _client.rpc('inspect_customer_return', params: {
      'p_order_item_id': orderItemId,
      'p_returned_quantity': returnedQuantity,
      'p_sellable_quantity': sellableQuantity,
      'p_inspection_note': inspectionNote,
      'p_request_id': requestId,
    });
  }

  Future<void> updateDeliveryStatus(String deliveryId, String status,
      {num? collected, List<Map<String, num>>? cashNotes}) async {
    if (status != 'delivered') {
      throw ArgumentError.value(
        status,
        'status',
        'Seule la confirmation de livraison est disponible via ce service',
      );
    }
    final result = await _client.rpc(
        cashNotes == null
            ? 'confirm_delivery_mission'
            : 'confirm_cod_delivery_with_notes',
        params: {
          'p_delivery_id': deliveryId,
          if (cashNotes == null && collected != null) 'p_collected': collected,
          if (cashNotes != null) 'p_notes': cashNotes,
        });
    if (result is! Map || result['success'] != true) {
      throw StateError(result is Map
          ? result['error']?.toString() ?? 'Remise refusée'
          : 'Remise refusée');
    }
  }
}
