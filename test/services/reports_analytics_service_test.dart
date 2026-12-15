import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/models/report_period.dart';
import 'package:loliexpress_erp/services/reports_analytics_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('report requests use the selected bounds and recompute totals',
      () async {
    final now = DateTime(2026, 12, 8);
    final today = ReportPeriod.fromSelection("Aujourd'hui", now);
    final month = ReportPeriod.fromSelection('Ce mois', now);
    final calls = <Uri>[];
    final client = SupabaseClient('https://example.test', 'test-key',
        httpClient: MockClient((request) async {
      calls.add(request.url);
      final bounds = request.url.queryParametersAll['order_date'];
      final rows = request.url.path.endsWith('/sales_orders')
          ? [
              {
                'order_date': today.startTimestamp,
                'currency': 'CDF',
                'total_amount': bounds!.first == 'gte.${today.startTimestamp}'
                    ? 4500
                    : 9000,
              },
            ]
          : [];
      return http.Response(jsonEncode(rows), 200,
          request: request, headers: {'content-type': 'application/json'});
    }));
    final service = ReportsAnalyticsService(client: client);
    addTearDown(client.dispose);
    expect((await service.getSalesMetrics(month))['totalRevenue'], 9000);
    expect((await service.getSalesMetrics(today))['totalRevenue'], 4500);
    expect(calls[0].queryParametersAll['order_date'],
        ['gte.${month.startTimestamp}', 'lt.${month.endTimestamp}']);
    expect(calls[2].queryParametersAll['order_date'],
        ['gte.${today.startTimestamp}', 'lt.${today.endTimestamp}']);
    expect(calls[3].queryParametersAll['sales_orders.order_date'],
        ['gte.${today.startTimestamp}', 'lt.${today.endTimestamp}']);
  });
}
