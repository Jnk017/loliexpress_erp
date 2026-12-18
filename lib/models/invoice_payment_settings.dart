class InvoicePaymentSettings {
  const InvoicePaymentSettings({
    required this.modes,
    required this.days,
    required this.defaultMode,
    required this.defaultDays,
    required this.terms,
  });

  static const initialDraft = InvoicePaymentSettings(
    modes: ['cash', 'delivery', 'term'],
    days: [15, 30, 45, 60, 90],
    defaultMode: 'term',
    defaultDays: 30,
    terms: {'cash': '', 'delivery': '', 'term': ''},
  );

  static const labels = {
    'cash': 'Espèces / Comptant',
    'delivery': 'Paiement à la livraison',
    'term': 'Paiement à terme',
  };

  factory InvoicePaymentSettings.fromRow(Map<String, dynamic> row) =>
      InvoicePaymentSettings(
        modes: List<String>.from(row['enabled_modes'] as List),
        days: List<int>.from(row['allowed_days'] as List)..sort(),
        defaultMode: row['default_mode'] as String,
        defaultDays: row['default_days'] as int,
        terms: Map<String, String>.from(row['terms'] as Map),
      );

  final List<String> modes;
  final List<int> days;
  final String defaultMode;
  final int defaultDays;
  final Map<String, String> terms;
}
