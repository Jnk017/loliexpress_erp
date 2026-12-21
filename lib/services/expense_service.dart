import 'package:supabase_flutter/supabase_flutter.dart';

class ExpenseService {
  static ExpenseService? _instance;
  static ExpenseService get instance => _instance ??= ExpenseService._();
  ExpenseService._();

  SupabaseClient get _client => Supabase.instance.client;

  Future<List<Map<String, dynamic>>> getExpenses(
      {String? status,
      String? userId,
      bool own = false,
      bool terminal = false,
      int limit = 50}) async {
    try {
      var query = _client.from('expenses').select('*');
      if (own) {
        userId = _client.auth.currentUser?.id;
        if (userId == null) return [];
      }
      if (terminal) {
        query = query.inFilter('status', ['paid', 'executed', 'rejected']);
      }
      if (status != null) query = query.eq('status', status);
      if (userId != null) query = query.eq('requested_by', userId);
      final response =
          await query.order('created_at', ascending: false).limit(limit);
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur chargement dépenses: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getPendingApprovals() async {
    try {
      final response = await _client
          .from('expenses')
          .select('*')
          .eq('status', 'pending_approval')
          .order('created_at', ascending: false);
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur chargement approbations: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getPendingPayments() async {
    try {
      final response = await _client
          .from('expenses')
          .select('*')
          .inFilter('status', ['pending_payment', 'approved'])
          .not('approved_by', 'is', null)
          .order('created_at', ascending: false);
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur chargement paiements: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getCategories() async => await _client
      .from('expense_categories')
      .select('id,label')
      .order('label');

  Future<String> createCategory(String label) async =>
      await _client.rpc('create_expense_category', params: {'p_label': label})
          as String;

  Future<void> createExpenseRequest({
    required String categoryId,
    required String description,
    required double amount,
    required String currency,
    String? beneficiary,
    String urgency = 'normal',
  }) async {
    await _client.rpc('submit_expense_request', params: {
      'p_category_id': categoryId,
      'p_description': description,
      'p_amount': amount,
      'p_currency': currency,
      'p_beneficiary': beneficiary,
      'p_urgency': urgency,
    });
  }

  Future<void> approveExpense(String expenseId, {String? comment}) =>
      _review(expenseId, true, comment);

  Future<void> rejectExpense(String expenseId, {required String reason}) =>
      _review(expenseId, false, reason);

  Future<void> _review(String expenseId, bool approve, String? comment) async {
    await _client.rpc('review_expense_request', params: {
      'p_expense_id': expenseId,
      'p_approve': approve,
      'p_comment': comment,
    });
  }

  Future<List<Map<String, dynamic>>> getPaymentAccounts(
      String expenseId) async {
    final rows = await _client.rpc('list_expense_payment_accounts', params: {
      'p_expense_id': expenseId,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<void> markAsPaid(String expenseId, Map<String, dynamic> quote) async {
    await _client.rpc('pay_expense_from_account', params: {
      'p_expense_id': expenseId,
      'p_kind': quote['kind'],
      'p_account_id': quote['id'],
      'p_payment_currency': quote['currency'],
      'p_expected_rate': quote['rate'],
      'p_expected_amount': quote['payment_amount'],
    });
  }

  Future<List<Map<String, dynamic>>> getExpenseRouting(Set<String> ids) async {
    if (ids.isEmpty) return [];
    final rows = await _client.rpc('list_expense_requesters', params: {
      'p_ids': ids.toList(),
    }) as List;
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> settleNonCashExpense(
    String expenseId,
    Map<String, dynamic> quote,
    String reference,
  ) async {
    await _client.rpc('settle_expense_from_account', params: {
      'p_expense_id': expenseId,
      'p_kind': 'bank',
      'p_account_id': quote['id'],
      'p_payment_currency': quote['currency'],
      'p_expected_rate': quote['rate'],
      'p_expected_amount': quote['payment_amount'],
      'p_reference': reference.trim(),
    });
  }

  Future<void> authorizePersonnelCashPayment(String expenseId) async {
    await _client.rpc('authorize_personnel_cash_payment', params: {
      'p_expense_id': expenseId,
    });
  }

  Future<void> confirmPersonnelCashPayment(String expenseId,
      Map<String, dynamic> quote, List<Map<String, num>> notes) async {
    await _client.rpc('confirm_personnel_cash_payment', params: {
      'p_expense_id': expenseId,
      'p_account_id': quote['id'],
      'p_payment_currency': quote['currency'],
      'p_expected_rate': quote['rate'],
      'p_expected_amount': quote['payment_amount'],
      'p_notes': notes,
    });
  }

  Future<Map<String, String>> personnelBeneficiaries(List<String> ids) async {
    if (ids.isEmpty) return {};
    final rows = await _client.rpc('list_personnel_expense_beneficiaries',
        params: {'p_expense_ids': ids}) as List;
    return {
      for (final row in rows)
        row['expense_id'] as String: row['full_name'] as String
    };
  }

  Future<List<Map<String, dynamic>>> getExpenseHistory(String expenseId) async {
    final rows = await _client.rpc('get_expense_activity', params: {
      'p_expense_id': expenseId,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<Map<String, dynamic>> getExpenseStats() async {
    try {
      final expenses =
          await _client.from('expenses').select('amount, currency, status');
      double totalCDF = 0, totalUSD = 0;
      int pending = 0, approved = 0, paid = 0, rejected = 0;
      for (final e in expenses) {
        final amount = (e['amount'] as num?)?.toDouble() ?? 0;
        if (e['currency'] == 'USD') {
          totalUSD += amount;
        } else {
          totalCDF += amount;
        }
        switch (e['status']) {
          case 'pending_approval':
            pending++;
            break;
          case 'pending_payment':
          case 'approved':
            approved++;
            break;
          case 'paid':
          case 'executed':
            paid++;
            break;
          case 'rejected':
            rejected++;
            break;
        }
      }
      return {
        'total_cdf': totalCDF,
        'total_usd': totalUSD,
        'pending': pending,
        'approved': approved,
        'paid': paid,
        'rejected': rejected,
        'total_count': expenses.length,
      };
    } catch (e) {
      throw Exception('Erreur stats dépenses: $e');
    }
  }
}
