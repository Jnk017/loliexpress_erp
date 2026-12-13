import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/report_period.dart';

class FinancialDashboardService {
  FinancialDashboardService({SupabaseClient? client})
      : _supabase = client ?? Supabase.instance.client;

  final SupabaseClient _supabase;
  RealtimeChannel? _channel;
  Timer? _refresh;

  void subscribe(void Function() onChange) {
    final channel = _supabase.channel('accounting_dashboard');
    for (final table in [
      'payments',
      'invoices',
      'expenses',
      'purchases',
      'cash_movements',
      'bank_transactions',
      'cash_registers',
      'bank_accounts',
    ]) {
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        callback: (_) {
          _refresh?.cancel();
          _refresh = Timer(const Duration(milliseconds: 300), onChange);
        },
      );
    }
    _channel = channel.subscribe();
  }

  Map<String, dynamic> _params(ReportPeriod period, String currency) => {
        'p_start': period.accountingStartTimestamp,
        'p_end': period.accountingEndTimestamp,
        'p_currency': currency,
      };

  Future<Map<String, dynamic>> load(ReportPeriod period, String currency,
      {bool includePosition = true}) async {
    final data = await _supabase.rpc('get_accounting_dashboard', params: {
      ..._params(period, currency),
      'p_include_position': includePosition,
    });
    return Map<String, dynamic>.from(data as Map);
  }

  Future<List<Map<String, dynamic>>> journal(
      ReportPeriod period, String currency, int offset) async {
    final rows = await _supabase.rpc('list_accounting_journal', params: {
      ..._params(period, currency),
      'p_offset': offset,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<List<Map<String, dynamic>>> getCashReconciliation() async {
    final rows = await _supabase.rpc('list_cash_reconciliation');
    return List<Map<String, dynamic>>.from(rows as List);
  }

  void dispose() {
    _refresh?.cancel();
    final channel = _channel;
    if (channel != null) unawaited(_supabase.removeChannel(channel));
  }
}
