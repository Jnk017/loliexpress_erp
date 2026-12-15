import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pdf;
import 'package:printing/printing.dart';

class OrderPrintService {
  const OrderPrintService();

  Future<void> printOrder(Map<String, dynamic> order) async {
    final reference = order['order_number'] as String;
    final safeReference = reference.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    await Printing.layoutPdf(
      name: 'bon-de-commande-$safeReference.pdf',
      format: PdfPageFormat.a4,
      onLayout: (_) => buildPdf(order),
    );
  }

  Future<Uint8List> buildPdf(Map<String, dynamic> order) async {
    final logo = await rootBundle.load('assets/images/loliexpress_emblem.png');
    final regular = await rootBundle.load('assets/fonts/Inter-Regular.ttf');
    final bold = await rootBundle.load('assets/fonts/Inter-Bold.ttf');
    final doc = pdf.Document(
        theme: pdf.ThemeData.withFont(
      base: pdf.Font.ttf(regular),
      bold: pdf.Font.ttf(bold),
    ));
    final customer = order['customers'] as Map?;
    final lines = (order['order_items'] as List).cast<Map>();
    if (lines.isEmpty) {
      throw const FormatException('Lignes de commande absentes');
    }
    final currency = order['currency'] as String;
    final number =
        NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: 2);
    String money(num value) => '${number.format(value)} $currency';

    doc.addPage(pdf.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (_) => [
        pdf.Image(pdf.MemoryImage(logo.buffer.asUint8List()),
            width: 96, height: 48),
        pdf.Header(level: 0, text: "Bon de commande ${order['order_number']}"),
        pdf.Text("Client : ${customer?['company_name'] ?? ''}"),
        if (DateTime.tryParse(order['order_date']?.toString() ?? '')
            case final date?)
          pdf.Text(DateFormat('dd/MM/yyyy').format(date.toLocal())),
        pdf.SizedBox(height: 16),
        pdf.TableHelper.fromTextArray(
          headers: [
            'Produit',
            'Conditionnement',
            'Qté',
            'Prix unitaire',
            'Total'
          ],
          data: [
            for (final line in lines)
              [
                (line['products'] as Map?)?['name'] ?? 'Article',
                line['sale_unit'] ?? line['sale_stock_unit'] ?? 'Pièce',
                line['sale_quantity'] ?? line['quantity'],
                money(line['sale_unit_price'] as num? ??
                    (line['unit_price'] as num) *
                        (line['base_units_per_sale_unit'] as num? ?? 1)),
                money(line['line_total'] as num),
              ],
          ],
        ),
        pdf.SizedBox(height: 16),
        pdf.Text("Sous-total : ${money(order['subtotal'] as num)}"),
        pdf.Text("Remise : ${money(order['discount_amount'] as num? ?? 0)}"),
        pdf.Text("TVA : ${money(order['tax_amount'] as num? ?? 0)}"),
        pdf.Header(
            level: 1, text: "Total : ${money(order['total_amount'] as num)}"),
      ],
    ));
    return doc.save();
  }
}
