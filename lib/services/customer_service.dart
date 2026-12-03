import 'package:supabase_flutter/supabase_flutter.dart';

class CustomerService {
  static CustomerService? _instance;
  static CustomerService get instance => _instance ??= CustomerService._();
  CustomerService._();

  SupabaseClient get _client => Supabase.instance.client;

  Future<List<Map<String, dynamic>>> getCustomers(
      {String? search, int limit = 50, int offset = 0}) async {
    try {
      var query = _client.from('customers').select();
      if (search != null && search.isNotEmpty) {
        query = query.or(
            'company_name.ilike.%$search%,contact_person.ilike.%$search%,email.ilike.%$search%');
      }
      final response = await query
          .order('company_name')
          .order('id')
          .range(offset, offset + limit - 1);
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur lors du chargement des clients: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getCustomerDirectory({String? search}) =>
      _readPages((offset, limit) =>
          getCustomers(search: search, offset: offset, limit: limit));

  Future<Map<String, dynamic>?> getCustomerById(String id) async {
    try {
      return await _client
          .from('customers')
          .select()
          .eq('id', id)
          .maybeSingle();
    } catch (e) {
      throw Exception('Erreur lors du chargement du client: $e');
    }
  }

  Future<Map<String, dynamic>> createCustomer(Map<String, dynamic> data) async {
    try {
      final response =
          await _client.from('customers').insert(data).select().single();
      return response;
    } catch (e) {
      throw Exception('Erreur lors de la création du client: $e');
    }
  }

  Future<Map<String, dynamic>> updateCustomer(
      String id, Map<String, dynamic> data) async {
    try {
      final response = await _client
          .from('customers')
          .update(data)
          .eq('id', id)
          .select()
          .single();
      return response;
    } catch (e) {
      throw Exception('Erreur lors de la mise à jour du client: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getCustomerOrders(
    String id, {
    DateTime? start,
    DateTime? endExclusive,
  }) =>
      _readPages((offset, limit) {
        var query = _client
            .from('sales_orders')
            .select(
                'id, order_number, order_date, delivery_date, order_status, currency, total_amount')
            .eq('customer_id', id);
        if (start != null && endExclusive != null) {
          query = query
              .eq('order_status', 'delivered')
              .gte('order_date', start.toUtc().toIso8601String())
              .lt('order_date', endExclusive.toUtc().toIso8601String());
        } else {
          query = query.inFilter('order_status',
              ['pending', 'confirmed', 'processing', 'shipped']);
        }
        return query
            .order('order_date', ascending: false)
            .order('id')
            .range(offset, offset + limit - 1);
      });

  Future<List<Map<String, dynamic>>> getCustomerOpenBalances(String id) =>
      _readPages((offset, limit) async {
        final balances = await _client
            .from('invoice_open_balances')
            .select('invoice_id, due_date, currency, outstanding_amount')
            .eq('customer_id', id)
            .order('due_date')
            .order('invoice_id')
            .range(offset, offset + limit - 1);
        if (balances.isEmpty) return balances;
        final invoices = await _client
            .from('invoices')
            .select('id, invoice_number')
            .eq('customer_id', id)
            .inFilter('id', balances.map((row) => row['invoice_id']).toList());
        final numbers = {
          for (final invoice in invoices)
            invoice['id']: invoice['invoice_number'],
        };
        return [
          for (final row in balances)
            {...row, 'invoice_number': numbers[row['invoice_id']]},
        ];
      });

  Future<List<Map<String, dynamic>>> _readPages(
    Future<List<Map<String, dynamic>>> Function(int, int) fetch,
  ) async {
    const pageSize = 100;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final page = await fetch(rows.length, pageSize);
      rows.addAll(page);
      if (page.length < pageSize) return rows;
    }
  }

  Future<void> deleteCustomer(String id) async {
    try {
      await _client.from('customers').delete().eq('id', id);
    } catch (e) {
      throw Exception('Erreur lors de la suppression du client: $e');
    }
  }

  Future<Map<String, dynamic>> getCustomerStats() async {
    try {
      final customers = await _client
          .from('customers')
          .select('id, credit_limit, current_balance');
      int total = customers.length;
      double totalCredit = 0;
      double totalBalance = 0;
      for (final c in customers) {
        totalCredit += (c['credit_limit'] as num?)?.toDouble() ?? 0;
        totalBalance += (c['current_balance'] as num?)?.toDouble() ?? 0;
      }
      return {
        'total_customers': total,
        'total_credit_limit': totalCredit,
        'total_outstanding': totalBalance,
      };
    } catch (e) {
      throw Exception('Erreur lors du calcul des statistiques clients: $e');
    }
  }
}
