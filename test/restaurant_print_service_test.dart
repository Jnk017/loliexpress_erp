import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/services/restaurant_print_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const printer = RestaurantPrintService();

  test('builds a kitchen slip and paid invoice for both paper formats',
      () async {
    final kitchen = await printer.kitchenPdf(
        table: 'Table 8', dish: 'Spaghetti', quantity: 2);
    final invoice = {
      'id': '6ad40dc4-86d0-4614-aa72-b4fda5736a8b',
      'invoice_number': 'INV-2026-00018',
      'invoice_date': '2026-12-18T09:16:35Z',
      'amount': 5000,
      'currency': 'CDF',
      'quantity': 2,
      'dish': 'Spaghetti',
      'table': '8',
      'customer': 'Comptoir',
    };
    final receipt = await printer.invoicePdf(invoice, thermal: true);
    final a4 = await printer.invoicePdf(invoice, thermal: false);
    for (final document in [kitchen, receipt, a4]) {
      expect(ascii.decode(document.take(5).toList()), '%PDF-');
      expect(document.length, greaterThan(1000));
    }
    expect(latin1.decode(kitchen), matches(r'/MediaBox\s*\[\s*0\s+0\s+164\.4'));
    expect(latin1.decode(receipt), matches(r'/MediaBox\s*\[\s*0\s+0\s+164\.4'));
    expect(latin1.decode(a4), matches(r'/MediaBox\s*\[\s*0\s+0\s+595\.2'));
  });
}
