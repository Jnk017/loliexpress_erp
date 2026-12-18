import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../models/report_format.dart';

class RestaurantPrintService {
  const RestaurantPrintService();

  static const thermalWidth = 58 * PdfPageFormat.mm;

  Future<pw.Document> _document() async {
    final regular = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
    final bold = await rootBundle.load('assets/fonts/Inter-Bold.ttf');
    return pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.ttf(regular),
        bold: pw.Font.ttf(bold),
      ),
    );
  }

  Future<Uint8List> kitchenPdf({
    required String table,
    required String dish,
    required int quantity,
  }) async {
    final document = await _document();
    document.addPage(pw.Page(
      pageFormat: const PdfPageFormat(thermalWidth, 110 * PdfPageFormat.mm,
          marginAll: 4 * PdfPageFormat.mm),
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Text('BON CUISINE', style: const pw.TextStyle(fontSize: 12)),
          pw.Text('Table $table',
              style:
                  pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold)),
          pw.Text('- - - - - - - - - - - - -'),
          pw.Text('$quantity × $dish',
              style:
                  pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
        ],
      ),
    ));
    return document.save();
  }

  Future<Uint8List> invoicePdf(Map invoice, {required bool thermal}) async {
    final document = await _document();
    final company = invoice['company'] as Map? ?? const {};
    final logo = thermal
        ? null
        : await rootBundle.load('assets/images/loliexpress_emblem.png');
    final currency = invoice['currency'] as String;
    final total = invoice['amount'] as num;
    final quantity = invoice['quantity'] as num;
    final reference = invoice['invoice_number'] as String;
    final date = DateTime.parse(invoice['invoice_date'] as String)
        .toUtc()
        .add(const Duration(hours: 1));
    final line = '${invoice['dish']}';
    const navy = PdfColor.fromInt(0xff1a1f36);
    final totalText = ReportFormat.money(total, currency);
    document.addPage(pw.MultiPage(
      pageFormat: thermal
          ? const PdfPageFormat(thermalWidth, 150 * PdfPageFormat.mm,
              marginAll: 4 * PdfPageFormat.mm)
          : PdfPageFormat.a4,
      build: (_) => [
        if (logo != null)
          pw.Image(pw.MemoryImage(logo.buffer.asUint8List()), width: 84),
        pw.Text(company['company_name']?.toString() ?? 'LoliExpress',
            style: pw.TextStyle(
                fontSize: thermal ? 12 : 20, fontWeight: pw.FontWeight.bold)),
        for (final key in thermal
            ? ['company_address', 'company_phone']
            : [
                'company_address',
                'company_phone',
                'company_email',
                'company_website'
              ])
          if (company[key] case final String value when value.trim().isNotEmpty)
            pw.Text(value, style: const pw.TextStyle(fontSize: 8)),
        if (!thermal)
          for (final (key, label) in [
            ('rccm', 'RCCM'),
            ('tax_identifier', 'NIF'),
            ('id_nat', 'Id Nat')
          ])
            if (company[key] case final String value
                when value.trim().isNotEmpty)
              pw.Text('$label · $value'),
        pw.SizedBox(height: 10),
        pw.Text('Facture $reference'),
        pw.Text(
            '${DateFormat('dd/MM/yyyy HH:mm').format(date)} · Table ${invoice['table']}'),
        if (invoice['customer'] case final String customer) pw.Text(customer),
        pw.SizedBox(height: 8),
        if (thermal) ...[
          pw.Text('- - - - - - - - - - - - -'),
          pw.Text('$quantity × $line'),
          pw.Text(totalText, textAlign: pw.TextAlign.right),
        ] else
          pw.TableHelper.fromTextArray(
            headerDecoration: const pw.BoxDecoration(color: navy),
            headerStyle: const pw.TextStyle(color: PdfColors.white),
            headers: ['Article', 'Quantité', 'Prix unitaire', 'Montant'],
            data: [
              [
                line,
                quantity,
                ReportFormat.money(total / quantity, currency),
                totalText
              ]
            ],
          ),
        pw.SizedBox(height: 8),
        pw.Text('Total payé · $totalText',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 10),
        pw.BarcodeWidget(
          data: invoice['id'] as String,
          barcode: pw.Barcode.qrCode(),
          drawText: false,
          width: 18 * PdfPageFormat.mm,
          height: 18 * PdfPageFormat.mm,
        ),
        pw.SizedBox(height: 6),
        pw.Text('Référence de vérification ERP',
            style: const pw.TextStyle(fontSize: 8)),
      ],
      footer: thermal
          ? null
          : (context) => pw.Text(
                'Document généré par LoliExpress ERP · ${context.pageNumber}/${context.pagesCount}',
                style: const pw.TextStyle(fontSize: 8),
              ),
    ));
    return document.save();
  }

  Future<void> printKitchen({
    required String table,
    required String dish,
    required int quantity,
  }) async {
    final bytes =
        await kitchenPdf(table: table, dish: dish, quantity: quantity);
    await Printing.layoutPdf(
      name: 'bon-cuisine.pdf',
      format: const PdfPageFormat(thermalWidth, 110 * PdfPageFormat.mm),
      onLayout: (_) => bytes,
    );
  }
}
