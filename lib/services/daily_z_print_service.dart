import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pdf;

Future<Uint8List> buildDailyZ(Map report, {required bool cash}) async {
  final session = report['session'] as Map;
  final id = session['id'] as String;
  final logo = await rootBundle.load('assets/images/loliexpress_emblem.png');
  final regular = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
  final bold = await rootBundle.load('assets/fonts/Inter-Bold.ttf');
  final lines = List<Map<String, dynamic>>.from(report['lines'] as List);
  final valuesVisible =
      lines.any((row) => row.containsKey('variance_value_cdf'));
  final columns = cash
      ? [
          ('Caisse', 'name'),
          ('Devise', 'currency'),
          ('Ouverture', 'opening_amount'),
          ('Encaissements', 'received'),
          ('Décaissements', 'paid'),
          ('Transferts reçus', 'transfer_in'),
          ('Transferts sortis', 'transfer_out'),
          ('Théorique', 'theoretical_amount'),
          ('Compté', 'closing_amount'),
          ('Écart', 'variance'),
          ('Perte', 'loss'),
        ]
      : [
          ('Produit', 'product_name'),
          ('Unité', 'unit'),
          ('Théorique ouv.', 'opening_theoretical'),
          ('Compté ouv.', 'opening_quantity'),
          ('Écart ouv.', 'opening_variance'),
          if (valuesVisible) ('Écart ouv. CDF', 'opening_variance_value_cdf'),
          ('Entrées', 'stock_in'),
          ('Sorties', 'stock_out'),
          ('Ajust.', 'adjustments'),
          ('Théorique clôt.', 'closing_theoretical'),
          ('Compté clôt.', 'closing_quantity'),
          ('Écart clôt.', 'variance'),
          if (valuesVisible) ('Écart clôt. CDF', 'variance_value_cdf'),
        ];
  final doc = pdf.Document(
      theme: pdf.ThemeData.withFont(
    base: pdf.Font.ttf(regular),
    bold: pdf.Font.ttf(bold),
  ));
  doc.addPage(pdf.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    maxPages: 500,
    header: (_) => pdf.Row(
      mainAxisAlignment: pdf.MainAxisAlignment.spaceBetween,
      children: [
        pdf.Image(
            pdf.MemoryImage(logo.buffer
                .asUint8List(logo.offsetInBytes, logo.lengthInBytes)),
            height: 40),
        pdf.Column(children: [
          pdf.Text(cash
              ? 'LoliExpress · Rapport Z caisse'
              : 'LoliExpress · Rapport Z stock'),
          pdf.Text('${report['warehouse']} · ${session['session_date']}'),
          pdf.Text(id, style: const pdf.TextStyle(fontSize: 8)),
        ]),
        pdf.BarcodeWidget(
            barcode: pdf.Barcode.qrCode(),
            data: id,
            drawText: false,
            width: 48,
            height: 48),
      ],
    ),
    footer: (context) => pdf.Text(
        'Document généré par LoliExpress ERP · ${context.pageNumber}/${context.pagesCount}'),
    build: (_) => [
      pdf.SizedBox(height: 12),
      if (lines.isEmpty)
        pdf.Text('Aucune ligne enregistrée dans cette session.'),
      if (lines.isNotEmpty)
        pdf.TableHelper.fromTextArray(
          headers: columns.map((column) => column.$1).toList(),
          headerStyle:
              pdf.TextStyle(fontSize: 8, fontWeight: pdf.FontWeight.bold),
          cellStyle: const pdf.TextStyle(fontSize: 8),
          cellPadding:
              const pdf.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          columnWidths: {
            for (var i = 0; i < columns.length; i++)
              i: pdf.FlexColumnWidth(i == 0 ? 2.2 : 1),
          },
          data: [
            for (final row in lines)
              [for (final column in columns) row[column.$2]?.toString() ?? '—'],
          ],
        ),
    ],
  ));
  return doc.save();
}
