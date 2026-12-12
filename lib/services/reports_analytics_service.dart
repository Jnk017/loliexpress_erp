import 'role_service.dart';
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
  Future<Map<String, dynamic>> getSalesMetrics(ReportPeriod period) async {
    try {
      // Total revenue
      final ordersResponse = await _supabase
          .from('sales_orders')
          .select('total_amount,order_date,currency,exchange_rate')
          .neq('order_status', 'cancelled')
          .gte('order_date', period.startTimestamp)
          .lt('order_date', period.endTimestamp)
          .order('order_date');

      final totalRevenue = _totalCdf(ordersResponse, 'total_amount');
      final chartData = [
        for (final order in ordersResponse)
          if (_totalCdf([order], 'total_amount') case final amount?)
            {'date': order['order_date'], 'amount': amount},
      ];

      // Sales by category
      final categoryResponse = await _supabase
          .from('order_items')
          .select('''
        quantity,
        line_total,
        sales_orders!inner(order_date),
        products!inner (
          name,
          category_id,
          product_categories!inner (name)
        )
      ''')
          .gte('sales_orders.order_date', period.startTimestamp)
          .lt('sales_orders.order_date', period.endTimestamp);

      return {
        'totalRevenue': totalRevenue,
        'chartData': chartData,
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
      return {
        'stockLevels': [],
        'lowStockItems': [],
        'totalProducts': 0,
        'timestamp': DateTime.now().toIso8601String(),
      };
    }
  }

  /// Fetch and calculate financial metrics including profitability
  Future<Map<String, dynamic>> getFinancialMetrics(ReportPeriod period) async {
    if (RoleService.instance.hasPermission('security.admin')) {
      final report = await _supabase.rpc('get_admin_total_report', params: {
        'p_start': period.startTimestamp,
        'p_end': period.endExclusive
            .toUtc()
            .subtract(const Duration(microseconds: 1))
            .toIso8601String(),
      }) as Map;
      final finance = report['finance'] as Map;
      final margin = report['gross_margin'] as Map?;
      final revenue = margin?['net_goods_revenue_cdf'] as num?;
      final profit = margin?['gross_margin_cdf'] as num?;
      return {
        'totalRevenue': finance['sales_cdf'],
        'totalExpenses': finance['expenses_cdf'],
        'netProfit': finance['net_profit_cdf'],
        'grossProfit': profit,
        'profitMargin': revenue != null && revenue > 0 && profit != null
            ? profit / revenue * 100
            : null,
        'timestamp': DateTime.now().toIso8601String()
      };
    }
    final orders = await _supabase
        .from('sales_orders')
        .select('total_amount,currency,exchange_rate')
        .neq('order_status', 'cancelled')
        .gte('order_date', period.startTimestamp)
        .lt('order_date', period.endTimestamp);
    final expenses = await _supabase
        .from('expenses')
        .select('amount,currency')
        .gte('expense_date', period.startDate)
        .lt('expense_date', period.endDate);
    return {
      'totalRevenue': _totalCdf(orders, 'total_amount'),
      'totalExpenses': _totalCdf(expenses, 'amount'),
      'timestamp': DateTime.now().toIso8601String()
    };
  }

  /// Fetch customer analytics metrics
  Future<Map<String, dynamic>> getCustomerMetrics(ReportPeriod period) async {
    try {
      // Top customers by revenue
      final customersResponse = await _supabase
          .from('sales_orders')
          .select('''
        customer_id,
        total_amount,currency,exchange_rate,
        customers!inner (company_name)
      ''')
          .neq('order_status', 'cancelled')
          .gte('order_date', period.startTimestamp)
          .lt('order_date', period.endTimestamp)
          .order('id');
      final customerTotals = <String, Map<String, dynamic>>{};
      for (final order in customersResponse) {
        final amount = _totalCdf([order], 'total_amount');
        if (amount == null) continue;
        final customer = order['customers'] as Map<String, dynamic>?;
        final total = customerTotals.putIfAbsent(
            order['customer_id'] as String,
            () =>
                {'name': customer?['company_name'] ?? 'Client', 'revenue': 0});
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
        'timestamp': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      debugPrint('Error fetching customer metrics: $e');
      rethrow;
    }
  }

  /// Fetch accounts receivable aging report
  Future<Map<String, dynamic>> getAgingReport() async {
    try {
      final response = await _supabase.from('invoices').select('''
            id,
            invoice_number,
            total_amount,
            amount_paid,
            due_date,
            payment_status,
            customer_id,
            customers!inner (
              company_name
            )
          ''').inFilter('payment_status', [
        'pending',
        'partial'
      ]).order('due_date', ascending: true);

      Map<String, List<Map<String, dynamic>>> agingBuckets = {
        'current': [],
        '30-day': [],
        '60-day': [],
        '90-day': [],
      };

      Map<String, double> agingTotals = {
        'current': 0,
        '30-day': 0,
        '60-day': 0,
        '90-day': 0,
      };

      for (var invoice in response) {
        final customer = invoice['customers'] as Map<String, dynamic>?;
        final totalAmount = (invoice['total_amount'] as num?)?.toDouble() ?? 0;
        final amountPaid = (invoice['amount_paid'] as num?)?.toDouble() ?? 0;
        final outstanding = totalAmount - amountPaid;
        final dueDate = DateTime.parse(invoice['due_date'] as String);
        final now = DateTime.now();
        final daysOverdue = now.difference(dueDate).inDays;

        String bucket = 'current';
        if (daysOverdue > 90) {
          bucket = '90-day';
        } else if (daysOverdue > 60) {
          bucket = '60-day';
        } else if (daysOverdue > 30) {
          bucket = '30-day';
        }

        final invoiceData = {
          'invoiceNumber': invoice['invoice_number'],
          'customer': customer?['company_name'] ?? 'Client inconnu',
          'amount': outstanding,
          'daysOverdue': daysOverdue > 0 ? daysOverdue : 0,
          'dueDate': invoice['due_date'],
        };

        agingBuckets[bucket]?.add(invoiceData);
        agingTotals[bucket] = (agingTotals[bucket] ?? 0) + outstanding;
      }

      final totalOutstanding = agingTotals.values.fold(0.0, (a, b) => a + b);

      return {
        'agingBuckets': agingBuckets,
        'agingTotals': agingTotals,
        'totalOutstanding': totalOutstanding,
        'timestamp': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      debugPrint('Error fetching aging report: $e');
      return {
        'agingBuckets': {
          'current': [],
          '30-day': [],
          '60-day': [],
          '90-day': []
        },
        'agingTotals': {'current': 0, '30-day': 0, '60-day': 0, '90-day': 0},
        'totalOutstanding': 0,
        'timestamp': DateTime.now().toIso8601String(),
      };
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
