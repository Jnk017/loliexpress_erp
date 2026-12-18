import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/operation_journal/operation_journal.dart';

void main() {
  testWidgets(
      'journal sends filters and displays only scoped rows returned by the RPC',
      (tester) async {
    final requests = <Map<String, dynamic>>[];
    Future<dynamic> request(
        String function, Map<String, dynamic>? params) async {
      Object payload;
      if (function == 'get_operation_journal_filter_options') {
        payload = {
          'sites': [
            {'id': 'site1', 'name': 'ISPT KIN'}
          ],
          'actors': [
            {'id': 'cash1', 'name': 'Caissier UAT'}
          ],
        };
      } else {
        final filters = params!;
        requests.add(filters);
        payload = filters['p_currency'] == 'USD'
            ? []
            : [
                {
                  'id': 'event1',
                  'operation_type': 'ristourne',
                  'reference_document': 'R-123',
                  'operation_date': '2026-12-17T09:00:00Z',
                  'amount': 402500,
                  'currency': 'CDF',
                  'direction': 'in',
                  'impact_summary': 'Crédit de trésorerie',
                  'actor_name': 'Caissier UAT',
                  'warehouse_name': 'ISPT KIN',
                  'source_table': 'cash_movements',
                  'source_id': 'source1',
                  'metadata': {},
                }
              ];
      }
      return payload;
    }

    tester.view.physicalSize = const Size(760, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
        MaterialApp(home: OperationJournalScreen(request: request)));
    await tester.pumpAndSettle();
    expect(find.textContaining('R-123'), findsOneWidget);
    await tester.tap(find.textContaining('R-123'));
    await tester.pumpAndSettle();
    expect(find.textContaining('cash_movements'), findsOneWidget);
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.widgetWithText(DropdownButtonFormField<String>, 'Devise'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USD').last);
    await tester.pumpAndSettle();
    expect(requests.last['p_currency'], 'USD');
    expect(find.textContaining('R-123'), findsNothing);
    expect(find.text('Aucune opération pour ces filtres.'), findsOneWidget);
  });
}
