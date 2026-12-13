import 'package:intl/intl.dart';

class ReportFormat {
  static String money(num? value, String currency) => value == null
      ? 'Indisponible'
      : '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: value % 1 == 0 && currency == 'CDF' ? 0 : 2).format(value)} $currency';

  static String percent(num? value) => value == null
      ? 'Indisponible'
      : '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: 2).format(value)} %';

  static String? change(num? current, num? previous) {
    if (current == null || previous == null || previous == 0) return null;
    final rate = (current - previous) / previous.abs() * 100;
    return '${rate > 0 ? '+' : ''}${percent(rate)}';
  }

  static String date(Object? value) {
    final date = DateTime.tryParse(value?.toString() ?? '');
    if (date == null) return value?.toString() ?? '';
    final day = value is String && RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(value)
        ? date
        : date.toUtc().add(const Duration(hours: 1));
    const months = [
      'Janv.',
      'Févr.',
      'Mars',
      'Avr.',
      'Mai',
      'Juin',
      'Juil.',
      'Août',
      'Sept.',
      'Oct.',
      'Nov.',
      'Déc.',
    ];
    return '${day.day} ${months[day.month - 1]} ${day.year}';
  }
}
