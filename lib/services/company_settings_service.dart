import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/invoice_payment_settings.dart';

class CompanySettingsService {
  const CompanySettingsService();

  SupabaseClient get _client => Supabase.instance.client;

  Future<Map<String, dynamic>> load() async {
    final result = await _client.rpc('get_company_settings');
    return Map<String, dynamic>.from(result as Map);
  }

  Future<InvoicePaymentSettings> loadInvoicePaymentSettings() async {
    final row =
        await _client.from('invoice_payment_settings').select().single();
    return InvoicePaymentSettings.fromRow(row);
  }

  Future<InvoicePaymentSettings?> findInvoicePaymentSettings() async {
    final row =
        await _client.from('invoice_payment_settings').select().maybeSingle();
    return row == null ? null : InvoicePaymentSettings.fromRow(row);
  }

  Future<void> saveInvoicePaymentSettings(
      InvoicePaymentSettings settings) async {
    await _client
        .from('invoice_payment_settings')
        .upsert({
          'singleton': true,
          'enabled_modes': settings.modes,
          'allowed_days': settings.days,
          'default_mode': settings.defaultMode,
          'default_days': settings.defaultDays,
          'terms': settings.terms,
        }, onConflict: 'singleton')
        .select('singleton')
        .single();
  }

  Future<Map<String, dynamic>> loadDocumentDefaults() async =>
      Map<String, dynamic>.from(
          await _client.rpc('get_document_defaults') as Map);

  Future<String> loadOrderCurrency() async {
    final defaults = await loadDocumentDefaults();
    final currency = defaults['default_currency'];
    return currency == 'USD' ? 'USD' : 'CDF';
  }

  Future<Map<String, dynamic>> save(Map<String, dynamic> patch) async {
    final result = await _client.rpc('update_company_settings', params: {
      'p_patch': patch,
    });
    return Map<String, dynamic>.from(result as Map);
  }
}
