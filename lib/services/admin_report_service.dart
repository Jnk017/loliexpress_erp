import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'company_settings_service.dart';
import '../models/report_period.dart';

class AdminReportService {
  static AdminReportService? _instance;
  static AdminReportService get instance =>
      _instance ??= AdminReportService._();
  AdminReportService._();

  SupabaseClient get _client => Supabase.instance.client;

  Future<Map<String, dynamic>> getTotalReport({
    required DateTime start,
    required DateTime end,
  }) async {
    final response = await _client.rpc(
      'get_admin_total_report',
      params: {
        'p_start': start.toUtc().toIso8601String(),
        'p_end': end.toUtc().toIso8601String(),
      },
    );
    return Map<String, dynamic>.from(response as Map);
  }

  Future<Map<String, dynamic>> getDashboardReport(ReportPeriod period) async {
    Future<Map<String, dynamic>> load(ReportPeriod value) => getTotalReport(
          start: DateTime.parse(value.accountingStartTimestamp),
          end: DateTime.parse(value.accountingEndTimestamp)
              .subtract(const Duration(microseconds: 1)),
        );
    final current = load(period);
    final previous = load(period.previous('Personnalisé'))
        .then<Map<String, dynamic>?>((report) => report,
            onError: (Object _) => null);
    final (report, comparison) = await (current, previous).wait;
    return {...report, if (comparison != null) 'previous': comparison};
  }

  Future<void> exportReportPdf(Map<String, dynamic> report) async {
    final company = await const CompanySettingsService().load();
    final bytes = await buildReportPdf(report, company: company);
    final date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    await Printing.sharePdf(bytes: bytes, filename: 'rapport_admin_$date.pdf');
  }

  static const _accent = PdfColor.fromInt(0xffbe1326);
  static const _ink = PdfColor.fromInt(0xff211c1e);
  static const _muted = PdfColor.fromInt(0xff594f53);
  static const _line = PdfColor.fromInt(0xffe6dfe1);
  static const _tint = PdfColor.fromInt(0xfff8eff1);

  Future<Uint8List> buildReportPdf(
    Map<String, dynamic> report, {
    required Map<String, dynamic> company,
  }) async {
    final regular = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
    final bold = await rootBundle.load('assets/fonts/Inter-Bold.ttf');
    final image =
        await rootBundle.load('assets/images/loliexpress_brand_logo.png');
    final logo = pw.MemoryImage(image.buffer.asUint8List(
      image.offsetInBytes,
      image.lengthInBytes,
    ));
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.ttf(regular),
        bold: pw.Font.ttf(bold),
      ),
      title: 'Rapport de gestion',
    );
    final companyName = _text(company, 'company_name') ?? 'LoliExpress';
    final finance = report['finance'] as Map? ?? {};
    final operations = report['operations'] as Map? ?? {};
    final margin = report['gross_margin'] as Map?;
    final marginIncomplete = margin != null &&
        ((margin['missing_costs'] as num? ?? 0) > 0 ||
            (margin['missing_exchange_rates'] as num? ?? 0) > 0);
    final unvaluedStock = operations['stock_unvalued_positions'] as num? ?? 0;
    final period = report['period'] as Map? ?? {};
    final start = _date(period['start']);
    final end = _date(period['end']);

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      header: (_) => _header(logo, companyName, company),
      footer: (page) =>
          _footer(page, companyName, _text(company, 'pdf_footer')),
      build: (_) => [
        pw.SizedBox(height: 22),
        pw.Text('Rapport de gestion', style: _style(27, bold: true)),
        pw.SizedBox(height: 5),
        if (start != null && end != null)
          pw.Text('Période du $start au $end',
              style: _style(11, color: _muted)),
        pw.SizedBox(height: 18),
        _metricSection('Résultats de la période', [
          ('Ventes livrées nettes HT', margin?['net_goods_revenue_cdf']),
          ('Résultat net', finance['net_profit_cdf']),
          ('Dépenses', finance['expenses_cdf']),
          ('Achats', finance['purchase_cost_cdf']),
          if (finance.containsKey('supplier_rebates_received_cdf'))
            ('Ristournes encaissées', finance['supplier_rebates_received_cdf']),
        ]),
        pw.SizedBox(height: 18),
        if (margin != null) ...[
          _metricSection('Marge brute sur marchandises', [
            ('Ventes livrées nettes HT', margin['net_goods_revenue_cdf']),
            (
              'Coût des marchandises vendues',
              margin['net_cost_of_goods_sold_cdf']
            ),
            ('Marge brute', margin['gross_margin_cdf']),
          ]),
          if (marginIncomplete) ...[
            pw.SizedBox(height: 8),
            pw.Text(
                'Marge indisponible : coûts de sortie ou taux de change d’origine manquants.',
                style: _style(10, color: _muted)),
          ],
          pw.SizedBox(height: 18),
        ],
        _metricSection('Situation actuelle', [
          ('Créances', operations['receivables_cdf']),
          ('Valeur du stock', operations['stock_value_cdf']),
          ('Caisse', operations['cash_balance_cdf']),
          ('Banques', operations['bank_balance_cdf']),
        ]),
        if (unvaluedStock > 0) ...[
          pw.SizedBox(height: 8),
          pw.Text(
              'Valeur totale du stock indisponible · coûts d’ouverture manquants.',
              style: _style(10, color: _muted)),
        ],
      ],
    ));
    return pdf.save();
  }

  pw.Widget _header(
      pw.MemoryImage logo, String name, Map<String, dynamic> company) {
    final address = _text(company, 'company_address');
    final phone = _text(company, 'company_phone');
    final email = _text(company, 'sender_email');
    final taxId = _text(company, 'tax_identifier');
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(height: 4, color: _accent),
        pw.SizedBox(height: 14),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Image(logo, width: 105, height: 85, fit: pw.BoxFit.contain),
            pw.SizedBox(width: 15),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(name, style: _style(17, bold: true)),
                  pw.SizedBox(height: 4),
                  for (final value in [
                    address,
                    phone == null ? null : 'Tél. $phone',
                    email,
                    taxId == null ? null : 'Identifiant fiscal $taxId',
                  ].whereType<String>())
                    pw.Text(value, style: _style(9, color: _muted)),
                ],
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 12),
        pw.Divider(color: _line),
      ],
    );
  }

  pw.Widget _metricSection(String title, List<(String, Object?)> metrics) {
    final amounts = NumberFormat('#,##0.00', 'fr');
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(
          color: _tint,
          padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: pw.Text(title, style: _style(13, bold: true, color: _accent)),
        ),
        for (final (label, value) in metrics)
          pw.Container(
            decoration: const pw.BoxDecoration(
              border: pw.Border(bottom: pw.BorderSide(color: _line)),
            ),
            padding:
                const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(label, style: _style(11)),
                pw.Text(
                  value is num
                      ? '${amounts.format(value).replaceAll(' ', ' ')} CDF'
                      : '—',
                  style: _style(11, bold: true),
                ),
              ],
            ),
          ),
      ],
    );
  }

  pw.Widget _footer(pw.Context page, String companyName, String? footer) =>
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Divider(color: _line),
          pw.Row(
            children: [
              pw.Expanded(
                  child: pw.Text(footer ?? companyName,
                      style: _style(8, color: _muted))),
              pw.SizedBox(width: 12),
              pw.Text('Page ${page.pageNumber} / ${page.pagesCount}',
                  style: _style(8, color: _muted)),
            ],
          ),
        ],
      );

  pw.TextStyle _style(double size,
          {bool bold = false, PdfColor color = _ink}) =>
      pw.TextStyle(
          fontSize: size,
          color: color,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal);

  String? _date(Object? value) {
    final date = value is String ? DateTime.tryParse(value) : null;
    return date == null
        ? null
        : DateFormat('dd/MM/yyyy').format(date.toLocal());
  }

  String? _text(Map<String, dynamic> data, String key) {
    final text = (data[key] as String?)?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}
