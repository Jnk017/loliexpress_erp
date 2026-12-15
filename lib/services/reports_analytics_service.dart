import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/report_period.dart';

class ReportsAnalyticsService {
  ReportsAnalyticsService({SupabaseClient? client})
      : _supabase = client ?? Supabase.instance.client;

  final SupabaseClient _supabase;

  // Realtime subscriptions
  RealtimeChannel? _salesOrdersChannel;
  RealtimeChannel? _invoicesChannel;
  RealtimeChannel? _paymentsChannel;
  RealtimeChannel? _inventoryChannel;

  void initializeRealtimeSubscriptions(VoidCallback onChange) {
    // Subscribe to sales_orders for sales analytics
    _salesOrdersChannel = _supabase
        .channel('sales_orders_analytics')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'sales_orders',
          callback: (_) => onChange(),
        )
        .subscribe();

    // Subscribe to invoices for financial analytics and aging report
    _invoicesChannel = _supabase
        .channel('invoices_analytics')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'invoices',
          callback: (_) => onChange(),
        )
        .subscribe();

    // Subscribe to payments for receivables aging updates
    _paymentsChannel = _supabase
        .channel('payments_analytics')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'payments',
          callback: (_) => onChange(),
        )
        .subscribe();

    // Subscribe to inventory_stock for inventory analytics
    _inventoryChannel = _supabase
        .channel('inventory_analytics')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'inventory_stock',
          callback: (_) => onChange(),
        )
        .subscribe();
  }

  static double? _totalCdf(Iterable<Map<String, dynamic>> rows, String field) {
    var sum = 0.0;
    for (final row in rows) {
      final amount = row[field];
      final rate = row['currency'] == 'CDF'
          ? 1
          : row['currency'] == 'USD'
              ? row['exchange_rate']
              : null;
      if (amount is! num || rate is! num || !rate.isFinite || rate <= 0) {
        return null;
      }
      sum += amount * rate;
    }
    return sum;
  }

  Future<List<Map<String, dynamic>>> cashFlow(ReportPeriod period) async {
    final totals = <(String, String), num>{};
    for (final (table, field, date) in [
      ('cash_movements', 'movement_type', 'created_at'),
      ('bank_transactions', 'transaction_type', 'transaction_date')
    ]) {
      for (var offset = 0;; offset += 500) {
        final rows = await _supabase
            .from(table)
            .select('amount,currency,$field')
            .gte(date, period.startTimestamp)
            .lt(date, period.endTimestamp)
            .order('id')
            .range(offset, offset + 499);
        for (final row in rows) {
          final amount = row['amount'];
          final currency = row['currency'];
          final label = switch (row[field]) {
            'in' || 'credit' => 'Entrées',
            'out' || 'debit' => 'Sorties',
            _ => null
          };
          if (label != null &&
              currency is String &&
              amount is num &&
              amount > 0) {
            totals.update((currency, label), (value) => value + amount,
                ifAbsent: () => amount);
          }
        }
        if (rows.length < 500) break;
      }
    }
    return [
      for (final entry in totals.entries)
        {'currency': entry.key.$1, 'label': entry.key.$2, 'amount': entry.value}
    ];
  }

  /// Fetch and calculate sales metrics
  Future<Map<String, dynamic>> getSalesMetrics(ReportPeriod period,
      {String? currency}) async {
    try {
      // Total revenue
      var orderQuery = _supabase
          .from('sales_orders')
          .select('total_amount,order_date,currency,exchange_rate')
          .neq('order_status', 'cancelled')
          .gte(
              'order_date',
              currency == null
                  ? period.startTimestamp
                  : period.accountingStartTimestamp)
          .lt(
              'order_date',
              currency == null
                  ? period.endTimestamp
                  : period.accountingEndTimestamp);
      if (currency != null) orderQuery = orderQuery.eq('currency', currency);
      final ordersResponse = await orderQuery.order('order_date');

      final totalRevenue = currency == null
          ? _totalCdf(ordersResponse, 'total_amount')
          : ordersResponse.fold<num>(
              0, (sum, row) => sum + (row['total_amount'] as num));
      final chartData = [
        for (final order in ordersResponse)
          if ((currency == null
                  ? _totalCdf([order], 'total_amount')
                  : order['total_amount'] as num?)
              case final amount?)
            {'date': order['order_date'], 'amount': amount},
      ];

      // Sales by category
      var categoryQuery = _supabase
          .from('order_items')
          .select('''
        quantity,
        line_total,
        sales_orders!inner(order_date,currency,order_status),
        products!inner (
          name,
          category_id,
          product_categories!inner (name)
        )
      ''')
          .gte(
              'sales_orders.order_date',
              currency == null
                  ? period.startTimestamp
                  : period.accountingStartTimestamp)
          .lt(
              'sales_orders.order_date',
              currency == null
                  ? period.endTimestamp
                  : period.accountingEndTimestamp)
          .neq('sales_orders.order_status', 'cancelled');
      if (currency != null) {
        categoryQuery = categoryQuery.eq('sales_orders.currency', currency);
      }
      final categoryResponse = await categoryQuery;

      return {
        'totalRevenue': totalRevenue,
        'chartData': chartData,
        'transactionCount': ordersResponse.length,
        'categoryData': categoryResponse,
        'timestamp': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      debugPrint('Error fetching sales metrics: $e');
      rethrow;
    }
  }

  /// Fetch and calculate inventory metrics
  Future<Map<String, dynamic>> getInventoryMetrics() async {
    try {
      // Stock levels by product
      final stockResponse = await _supabase.from('inventory_stock').select('''
            quantity,
            reorder_level,
            products!inner (
              name,
              sku
            )
          ''').order('quantity', ascending: true);

      // Low stock items
      List<Map<String, dynamic>> lowStockItems = [];
      List<Map<String, dynamic>> stockLevels = [];

      for (var item in stockResponse) {
        final product = item['products'] as Map<String, dynamic>?;
        final quantity = (item['quantity'] as num?)?.toInt() ?? 0;
        final reorderLevel = (item['reorder_level'] as num?)?.toInt() ?? 10;

        stockLevels.add({
          'product': product?['name'] ?? 'Unknown',
          'quantity': quantity,
        });

        if (quantity <= reorderLevel) {
          lowStockItems.add({
            'product': product?['name'] ?? 'Unknown',
            'sku': product?['sku'] ?? 'N/A',
            'quantity': quantity,
            'reorderLevel': reorderLevel,
          });
        }
      }

      return {
        'stockLevels': stockLevels,
        'lowStockItems': lowStockItems,
        'totalProducts': stockLevels.length,
        'outOfStock': stockLevels.where((row) => row['quantity'] == 0).length,
        'lowStock':
            lowStockItems.where((row) => (row['quantity'] as int) > 0).length,
        'healthyStock': stockLevels.length - lowStockItems.length,
        'timestamp': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      debugPrint('Error fetching inventory metrics: $e');
      rethrow;
    }
  }

  Map<String, dynamic> _financialParams(ReportPeriod period, String currency) =>
      {
        'p_start': period.accountingStartTimestamp,
        'p_end': period.accountingEndTimestamp,
        'p_currency': currency,
      };

  Future<Map<String, dynamic>> getDecisionReport(
      ReportPeriod period, String currency) async {
    final response = await _supabase.rpc('get_decision_report',
        params: _financialParams(period, currency));
    return Map<String, dynamic>.from(response as Map);
  }

  Future<Map<String, dynamic>> getFinancialMetrics(ReportPeriod period,
      {String currency = 'CDF'}) async {
    final report = await _supabase.rpc('get_report_profit',
        params: _financialParams(period, currency));
    return Map<String, dynamic>.from(report as Map);
  }

  Future<List<Map<String, dynamic>>> getReportTransactions(
      ReportPeriod period, String currency, String kind,
      {int offset = 0}) async {
    final rows = await _supabase.rpc('list_report_transactions', params: {
      ..._financialParams(period, currency),
      'p_kind': kind,
      'p_offset': offset,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<List<Map<String, dynamic>>> getWarehouseMovements(
      ReportPeriod period) async {
    final grouped = <String, Map<String, dynamic>>{};
    for (var offset = 0;; offset += 500) {
      final rows = await _supabase
          .from('stock_movements')
          .select('warehouse_id,movement_type,warehouse_locations(name)')
          .gte('created_at', period.accountingStartTimestamp)
          .lt('created_at', period.accountingEndTimestamp)
          .order('id')
          .range(offset, offset + 499);
      for (final row in rows) {
        final site = row['warehouse_id'] as String;
        final entry = grouped.putIfAbsent(
            site,
            () => {
                  'name':
                      (row['warehouse_locations'] as Map?)?['name'] ?? 'Dépôt',
                  'total': 0,
                });
        entry['total'] = (entry['total'] as int) + 1;
      }
      if (rows.length < 500) return grouped.values.toList();
    }
  }

  /// Fetch customer analytics metrics
  Future<Map<String, dynamic>> getCustomerMetrics(ReportPeriod period,
      {String? currency}) async {
    try {
      // Top customers by revenue
      var customerQuery = _supabase
          .from('sales_orders')
          .select('''
        customer_id,
        total_amount,currency,exchange_rate,
        customers!inner (company_name)
      ''')
          .neq('order_status', 'cancelled')
          .gte(
              'order_date',
              currency == null
                  ? period.startTimestamp
                  : period.accountingStartTimestamp)
          .lt(
              'order_date',
              currency == null
                  ? period.endTimestamp
                  : period.accountingEndTimestamp);
      if (currency != null) {
        customerQuery = customerQuery.eq('currency', currency);
      }
      final customersResponse = await customerQuery.order('id');
      final customerTotals = <String, Map<String, dynamic>>{};
      for (final order in customersResponse) {
        final amount = currency == null
            ? _totalCdf([order], 'total_amount')
            : order['total_amount'] as num?;
        if (amount == null) continue;
        final customer = order['customers'] as Map<String, dynamic>?;
        final total = customerTotals.putIfAbsent(
            order['customer_id'] as String,
            () => {
                  'name': customer?['company_name'] ?? 'Client',
                  'revenue': 0,
                  'orders': 0
                });
        total['orders'] = (total['orders'] as int) + 1;
        total['revenue'] = (total['revenue'] as num) + amount;
      }
      final topCustomers = customerTotals.values.toList();
      // Total active customers
      final activeCustomersResponse =
          await _supabase.from('customers').select('id').eq('is_active', true);

      final activeCustomersCount = activeCustomersResponse.length;

      return {
        'topCustomers': topCustomers,
        'activeCustomersCount': activeCustomersCount,
        'returningCustomers': topCustomers
            .where((customer) => (customer['orders'] as int) > 1)
            .length,
        'orders': customersResponse.length,
        'timestamp': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      debugPrint('Error fetching customer metrics: $e');
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> getAgingReport(String currency) async {
    final rows = <Map<String, dynamic>>[];
    for (var offset = 0;; offset += 500) {
      final page = await _supabase
          .from('invoice_open_balances')
          .select('invoice_id,customer_id,due_date,currency,outstanding_amount')
          .eq('currency', currency)
          .gt('outstanding_amount', 0)
          .order('due_date')
          .order('invoice_id')
          .range(offset, offset + 499);
      rows.addAll(page);
      if (page.length < 500) return rows;
    }
  }

  /// Cleanup subscriptions
  void dispose() {
    _salesOrdersChannel?.unsubscribe();
    _invoicesChannel?.unsubscribe();
    _paymentsChannel?.unsubscribe();
    _inventoryChannel?.unsubscribe();
  }
}
