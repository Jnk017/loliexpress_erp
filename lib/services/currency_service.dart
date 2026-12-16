import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'role_service.dart';

class CurrencyService {
  static CurrencyService? _instance;
  static CurrencyService get instance => _instance ??= CurrencyService._();
  CurrencyService._();

  static const String defaultCurrency = 'CDF';
  static const List<String> supportedCurrencies = ['CDF', 'USD'];

  double _exchangeRate = 2750.0; // 1 USD = 2750 CDF (default)
  String _displayCurrency = defaultCurrency;

  double get exchangeRate => _exchangeRate;
  String get displayCurrency => _displayCurrency;

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _exchangeRate = prefs.getDouble('exchange_rate') ?? 2750.0;
    _displayCurrency = prefs.getString('display_currency') ?? defaultCurrency;
  }

  Future<void> setExchangeRate(double rate) async {
    _exchangeRate = rate;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('exchange_rate', rate);
  }

  Future<({double buyer, double seller})?> loadExchangeQuote() async {
    final row = await Supabase.instance.client
        .from('exchange_rates')
        .select('buyer_rate,seller_rate')
        .eq('currency_pair', 'USD/CDF')
        .maybeSingle();
    final buyer = row?['buyer_rate'] as num?;
    final seller = row?['seller_rate'] as num?;
    if (buyer == null || seller == null) return null;
    return (buyer: buyer.toDouble(), seller: seller.toDouble());
  }

  Future<void> saveExchangeQuote(double buyer, double seller) async {
    if (!buyer.isFinite ||
        !seller.isFinite ||
        buyer <= 0 ||
        seller < buyer ||
        seller >= 1e12) {
      throw ArgumentError('Taux acheteur et vendeur invalides');
    }
    if (RoleService.instance.hasPermission('fx.rates.set') &&
        !RoleService.instance.hasPermission('fx.rates.manage')) {
      await Supabase.instance.client.rpc('set_accounting_exchange_quote',
          params: {'p_buyer': buyer, 'p_seller': seller});
      return;
    }
    await Supabase.instance.client.from('exchange_rates').upsert({
      'currency_pair': 'USD/CDF',
      'buyer_rate': buyer,
      'seller_rate': seller,
      'rate': (buyer + seller) / 2,
      'source': 'manual',
      'effective_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'currency_pair');
  }

  Future<double?> loadOfficialExchangeRate() async {
    final row = await Supabase.instance.client
        .from('exchange_rates')
        .select('rate')
        .eq('currency_pair', 'USD/CDF')
        .maybeSingle();
    return (row?['rate'] as num?)?.toDouble();
  }

  Future<void> saveOfficialExchangeRate(double rate) async {
    if (!rate.isFinite || rate < 0.000001 || rate >= 1000000000000) {
      throw ArgumentError.value(rate, 'rate', 'Taux USD/CDF invalide');
    }
    await Supabase.instance.client.from('exchange_rates').upsert({
      'currency_pair': 'USD/CDF',
      'rate': rate,
      'source': 'manual',
      'effective_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'currency_pair');
  }

  Future<void> setDisplayCurrency(String currency) async {
    if (!supportedCurrencies.contains(currency)) return;
    _displayCurrency = currency;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('display_currency', currency);
  }

  double convertToUSD(double amountCDF) => amountCDF / _exchangeRate;
  double convertToCDF(double amountUSD) => amountUSD * _exchangeRate;

  double convert(double amount, String fromCurrency, String toCurrency) {
    if (fromCurrency == toCurrency) {
      return amount;
    }
    if (fromCurrency == 'CDF' && toCurrency == 'USD') {
      return convertToUSD(amount);
    }
    if (fromCurrency == 'USD' && toCurrency == 'CDF') {
      return convertToCDF(amount);
    }
    return amount;
  }

  String formatAmount(double amount, String currency) {
    if (currency == 'USD') {
      return '\$${amount.toStringAsFixed(2)}';
    }
    return '${amount.toStringAsFixed(0)} FC';
  }

  String get currencySymbol => 'FC';
  String symbolFor(String currency) => currency == 'USD' ? '\$' : 'FC';
}
