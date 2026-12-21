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
          ('Théorique ouverture', 'opening_theoretical'),
          ('Compté ouverture', 'opening_quantity'),
          ('Écart ouverture', 'opening_variance'),
          if (valuesVisible)
            ('Écart ouverture CDF', 'opening_variance_value_cdf'),
          ('Entrées', 'stock_in'),
          ('Sorties', 'stock_out'),
          ('Ajust.', 'adjustments'),
          ('Théorique clôture', 'closing_theoretical'),
          ('Compté clôture', 'closing_quantity'),
          ('Écart clôture', 'variance'),
          if (valuesVisible) ('Écart clôture CDF', 'variance_value_cdf'),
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
      pdf.TableHelper.fromTextArray(
        headers: columns.map((column) => column.$1).toList(),
        data: [
          for (final row in lines)
            [for (final column in columns) row[column.$2]?.toString() ?? '—'],
        ],
      ),
    ],
  ));
  return doc.save();
}
