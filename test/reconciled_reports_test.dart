import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/models/report_format.dart';
import 'package:loliexpress_erp/models/report_period.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/chart_widget.dart';
import 'package:loliexpress_erp/services/analytics_pdf_service.dart';
import 'package:loliexpress_erp/services/reports_analytics_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final month = ReportPeriod.fromSelection('Ce mois', DateTime(2026, 3, 12));

  test(
      'calendar comparison and business boundaries preserve February and March',
      () {
    final previous = month.previous('Ce mois');
    expect(previous.startDate, '2026-02-01');
    expect(previous.endDate, '2026-03-01');
    expect(month.accountingStartTimestamp, '2026-02-28T23:00:00.000Z');
    expect(ReportFormat.percent(14.5299145), '14,53 %');
    expect(ReportFormat.money(5067000, 'CDF'), matches(r'^5\s067\s000 CDF$'));
    expect(ReportFormat.change(150, 100), '+50,00 %');
    expect(ReportFormat.change(15, 0), isNull);
    expect(ReportFormat.money(null, 'USD'), 'Indisponible');
  });

  test('financial report, aging and drill-down preserve the selected currency',
      () async {
    final calls = <http.Request>[];
    final client = SupabaseClient(
      'https://example.test',
      'test-key',
      httpClient: MockClient((request) async {
        calls.add(request);
        final response = request.url.path.endsWith('/get_report_profit')
            ? {
                'totalRevenue': 200,
                'totalExpenses': 20,
                'cogs': 100,
                'netProfit': 80
              }
            : <Map<String, dynamic>>[];
        return http.Response(jsonEncode(response), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(client.dispose);
    final service = ReportsAnalyticsService(client: client);
    expect(
        (await service.getFinancialMetrics(month,
            currency: 'USD'))['netProfit'],
        80);
    await service.getAgingReport('USD');
    await service.getReportTransactions(month, 'USD', 'sale', offset: 50);
    expect(jsonDecode(calls[0].body), containsPair('p_currency', 'USD'));
    expect(calls[1].url.path, '/rest/v1/invoice_open_balances');
    expect(calls[1].url.queryParameters['currency'], 'eq.USD');
    expect(jsonDecode(calls[2].body), {
      'p_start': month.accountingStartTimestamp,
      'p_end': month.accountingEndTimestamp,
      'p_currency': 'USD',
      'p_kind': 'sale',
      'p_offset': 50,
    });
  });

  testWidgets('donut legend opens the corresponding transaction group',
      (tester) async {
    String? selected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: ChartWidget(
        title: 'Rapport · CDF',
        currency: 'CDF',
        data: const [
          {'label': 'Ventes', 'amount': 75},
          {'label': 'Dépenses', 'amount': 25},
        ],
        onDrillDown: (value) => selected = value,
      )),
    ));
    expect(find.text('75 CDF · 75,00 %'), findsOneWidget);
    await tester.tap(find.text('Ventes'));
    expect(selected, 'Ventes');
  });

  test('branded export paginates long reports', () async {
    final bytes = await const AnalyticsPdfService().build(
      title: 'Compte de résultat',
      period: month,
      currency: 'CDF',
      rows: List.generate(140, (i) => ('Indicateur $i', '5 067 000 CDF')),
      exportedAt: DateTime.utc(2026, 3, 15),
    );
    final pdf = latin1.decode(bytes);
    expect(pdf, startsWith('%PDF'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
  });
}
