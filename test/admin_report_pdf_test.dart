import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/services/admin_report_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('administrative report embeds the company logo and font', () async {
    final pdf = await AdminReportService.instance.buildReportPdf({
      'period': {'start': '2026-12-01', 'end': '2026-12-02'},
      'sales': {'revenue_cdf': 12500.5},
    }, company: {
      'company_name': 'Société de recette',
      'company_address': 'Kinshasa',
      'company_phone': '+243 000 000 000',
      'tax_identifier': 'QA-123',
      'pdf_footer': 'Rapport confidentiel',
    });

    final structure = latin1.decode(pdf);
    expect(structure, startsWith('%PDF-'));
    expect(structure, contains('/Subtype/Image'));
    expect(structure, contains('/FontFile2'));
    expect(structure, contains('/ToUnicode'));
  });
}
