import 'package:supabase_flutter/supabase_flutter.dart';

class OrderService {
  static OrderService? _instance;
  static OrderService get instance => _instance ??= OrderService._();
  OrderService._() : _injectedClient = null;
  OrderService({SupabaseClient? client}) : _injectedClient = client;

  final SupabaseClient? _injectedClient;
  SupabaseClient get _client => _injectedClient ?? Supabase.instance.client;

  Future<List<Map<String, dynamic>>> getOrders(
      {String? status,
      String? customerId,
      int limit = 50,
      int offset = 0}) async {
    try {
      var query = _client.from('sales_orders').select(
          '*, customers(company_name,contact_person,address,quartier,commune,city,postal_code)');
      if (status != null) query = query.eq('order_status', status);
      if (customerId != null) query = query.eq('customer_id', customerId);
      final response = await query
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur lors du chargement des commandes: $e');
    }
  }

  Future<Map<String, dynamic>?> getOrderById(String id) async {
    try {
      return await _client
          .from('sales_orders')
          .select(
              '*, customers(company_name, contact_person, address, quartier, commune, city, phone, email), order_items(*, products(name, sku, unit_price))')
          .eq('id', id)
          .maybeSingle();
    } catch (e) {
      throw Exception('Erreur lors du chargement de la commande: $e');
    }
  }

  Future<Map<String, dynamic>?> getOrderForPrint(String id) async {
    try {
      return await _client
          .from('sales_orders')
          .select(
              '''id, order_number, order_date, currency, subtotal, discount_amount, tax_amount, total_amount,
                  customers(company_name), order_items(quantity, unit_price, line_total, sale_quantity,
                  sale_unit, sale_stock_unit, base_units_per_sale_unit, sale_unit_price, products(name))''')
          .eq('id', id)
          .maybeSingle();
    } catch (e) {
      throw Exception('Erreur lors du chargement de la commande: $e');
    }
  }

  Future<double> getOrderUnitPrice({
    required String customerId,
    required String productId,
    required String unit,
    String currency = 'CDF',
  }) async {
    final result = await _client.rpc('quote_order_sale_price', params: {
      'p_unit': unit,
      'p_customer_id': customerId,
      'p_product_id': productId,
      'p_currency': currency,
    });
    if (result is! num) {
      throw const FormatException('Tarif client invalide');
    }
    return result.toDouble();
  }

  Future<List<Map<String, dynamic>>> getOrdersToInvoice() async {
    final rows = await _client.rpc('list_orders_to_invoice');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<Map<String, dynamic>> issueInvoice({
    required String orderId,
    required DateTime dueDate,
    required bool homeDelivery,
    required double deliveryFee,
    String? paymentCondition,
    String? paymentMode,
    int? paymentDays,
  }) async {
    final result = await _client.rpc(
        paymentMode != null
            ? 'issue_order_invoice_with_payment_mode'
            : paymentCondition == null
                ? 'issue_order_invoice'
                : 'issue_order_invoice_with_terms',
        params: {
          'p_order_id': orderId,
          if (paymentMode != null) ...{
            'p_payment_mode': paymentMode,
            'p_payment_days': paymentDays,
          } else if (paymentCondition == null)
            'p_due_date': dueDate.toUtc().toIso8601String()
          else
            'p_payment_condition': paymentCondition,
          'p_home_delivery': homeDelivery,
          'p_delivery_fee': deliveryFee,
        });
    if (result is! Map) {
      throw const FormatException('Réponse de facturation invalide');
    }
    return Map<String, dynamic>.from(result);
  }

  Future<Map<String, dynamic>> createOrder({
    required String customerId,
    required List<Map<String, dynamic>> items,
    String? notes,
    double? discount,
    String currency = 'CDF',
    double? exchangeRate,
    String paymentType = 'cash',
  }) async {
    if (customerId.trim().isEmpty) {
      throw ArgumentError.value(
          customerId, 'customerId', 'Sélectionnez un client.');
    }
    if (items.isEmpty) {
      throw ArgumentError.value(
        items,
        'items',
        'Une commande doit contenir au moins un article',
      );
    }

    try {
      final response = await _client.rpc(
        'create_order_with_items',
        params: {
          'p_customer_id': customerId,
          'p_items': items
              .map((item) => {
                    'product_id': item['product_id'],
                    'quantity': item['quantity'],
                    if (item['unit'] != null) 'unit': item['unit'],
                    if (item['base_units_per_sale_unit'] != null)
                      'base_units_per_sale_unit':
                          item['base_units_per_sale_unit'],
                    if (item['sale_unit_price'] != null)
                      'sale_unit_price': item['sale_unit_price'],
                    if (item['unit_price'] != null)
                      'unit_price': item['unit_price'],
                  })
              .toList(),
          'p_notes': notes,
          'p_currency': currency,
          'p_exchange_rate': exchangeRate,
          'p_payment_type': paymentType,
          'p_discount': discount ?? 0,
        },
      );
      if (response is! Map) {
        throw const FormatException('Réponse RPC de commande invalide');
      }
      return Map<String, dynamic>.from(response);
    } catch (e) {
      throw Exception('Erreur lors de la création de la commande: $e');
    }
  }

  Future<Map<String, dynamic>> updateOrderStatus(
      String orderId, String newStatus) async {
    try {
      final response = await _client.rpc(
        'transition_order_status',
        params: {
          'p_order_id': orderId,
          'p_new_status': newStatus,
        },
      );
      if (response is! Map) {
        throw const FormatException('Réponse RPC de statut invalide');
      }
      return Map<String, dynamic>.from(response);
    } catch (e) {
      throw Exception('Erreur lors de la mise à jour du statut: $e');
    }
  }

  Future<Map<String, dynamic>> getSalesRepPerformance() async {
    final data = await _client.rpc('get_sales_rep_monthly_performance');
    return Map<String, dynamic>.from(data as Map);
  }

  Future<Map<String, dynamic>> getOrderStats() async {
    try {
      var total = 0;
      var pending = 0;
      var delivered = 0;
      final totals = <String, int>{};
      for (var offset = 0;; offset += 500) {
        final orders = await _client
            .from('sales_orders')
            .select('order_status,total_amount,currency')
            .neq('order_status', 'cancelled')
            .order('id')
            .range(offset, offset + 499);
        total += orders.length;
        for (final order in orders) {
          if (order['order_status'] == 'pending') pending++;
          if (order['order_status'] == 'delivered') delivered++;
          final currency = order['currency'];
          final amount = order['total_amount'];
          if ((currency == 'CDF' || currency == 'USD') && amount is num) {
            totals.update(
                currency as String, (value) => value + (amount * 100).round(),
                ifAbsent: () => (amount * 100).round());
          }
        }
        if (orders.length < 500) break;
      }
      return {
        'total': total,
        'pending': pending,
        'delivered': delivered,
        'totals_by_currency': {
          for (final row in totals.entries) row.key: row.value / 100
        },
      };
    } catch (e) {
      throw Exception('Erreur lors du calcul des statistiques: $e');
    }
  }
}
