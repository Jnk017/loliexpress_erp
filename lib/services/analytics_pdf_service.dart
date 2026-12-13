import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/report_format.dart';
import '../models/report_period.dart';

class AnalyticsPdfService {
  const AnalyticsPdfService();

  Future<Uint8List> build({
    required String title,
    required ReportPeriod period,
    required String currency,
    required List<(String, String)> rows,
    DateTime? exportedAt,
  }) async {
    final emblem =
        await rootBundle.load('assets/images/loliexpress_emblem.png');
    final regular = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
    final bold = await rootBundle.load('assets/fonts/Inter-Bold.ttf');
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.ttf(regular),
        bold: pw.Font.ttf(bold),
      ),
    );
    final lastDay = DateTime(period.endExclusive.year,
        period.endExclusive.month, period.endExclusive.day - 1);
    final endDate = lastDay.toIso8601String().split('T').first;
    final logo = pw.MemoryImage(
        emblem.buffer.asUint8List(emblem.offsetInBytes, emblem.lengthInBytes));
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      maxPages: 1000,
      header: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Image(logo, height: 38, width: 90),
          pw.Text(title,
              style:
                  pw.TextStyle(fontSize: 19, fontWeight: pw.FontWeight.bold)),
          pw.Text(
              "Période du ${ReportFormat.date(period.startDate)} au ${ReportFormat.date(endDate)} · $currency"),
          pw.Text(
              "Export du ${ReportFormat.date(exportedAt ?? DateTime.now())}"),
          pw.SizedBox(height: 12),
        ],
      ),
      footer: (context) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text('Document généré par LoliExpress ERP'),
          pw.Text('${context.pageNumber} / ${context.pagesCount}'),
        ],
      ),
      build: (_) => [
        pw.TableHelper.fromTextArray(
          headers: ['Indicateur', 'Valeur'],
          data: [
            for (final row in rows) [row.$1, row.$2]
          ],
        ),
      ],
    ));
    return doc.save();
  }
}
