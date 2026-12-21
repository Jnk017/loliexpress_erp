import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/stock_sessions/stock_sessions.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <Map<String, dynamic>>[];
  var open = false;
  var pending = false;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        final Object? result;
        switch (request.url.pathSegments.last) {
          case 'is_daily_stock_open':
            result = open;
          case 'daily_control_sessions':
            result = [
              if (pending)
                {
                  'id': 'session',
                  'session_date': '2026-12-20',
                  'status': 'pending_opening_approval'
                }
            ];
          case 'list_daily_stock_count':
            result = [
              {
                'id': 'row',
                'product_id': 'product',
                'quantity': 10,
                'products': {'name': 'Eau', 'unit_of_measure': 'pièce'},
              },
            ];
          case 'list_stock_count_responsibles':
            result = [
              {'id': 'keeper', 'full_name': 'Magasinier du site'}
            ];
          case 'submit_stock_session_count':
            calls.add(jsonDecode(request.body) as Map<String, dynamic>);
            pending = true;
            result = 'session';
          default:
            throw StateError('Unexpected request ${request.url}');
        }
        return http.Response(jsonEncode(result), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
  });
  tearDownAll(() async => Supabase.instance.dispose());

  test('movement availability follows approved session status from the RPC',
      () async {
    open = false;
    expect(await StockSessions.isOpen('site'), isFalse);
    open = true;
    expect(await StockSessions.isOpen('site'), isTrue);
  });

  testWidgets('opening requires actual counts and a reason for the difference',
      (tester) async {
    await tester
        .pumpWidget(const MaterialApp(home: StockSessions(site: 'site')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ouvrir le stock'));
    await tester.pumpAndSettle();
    final submit = find.widgetWithText(FilledButton, 'Soumettre au Comptable');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Quantité physique'), '8');
    await tester.pumpAndSettle();
    expect(find.text('Écart · -2 pièce'), findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(find.widgetWithText(
        DropdownButtonFormField<String>, 'Motif de l’écart'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Casse').last);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    final responsible = find.widgetWithText(
      DropdownButtonFormField<String>,
      'Responsable du site',
    );
    await tester.ensureVisible(responsible);
    await tester.tap(responsible);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Magasinier du site').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(calls.single, containsPair('p_opening', true));
    expect(calls.single, containsPair('p_counts', {'product': 8}));
    expect(calls.single, containsPair('p_reason', 'casse'));
    expect(calls.single, containsPair('p_responsible', 'keeper'));
    expect(find.text('Ouverture à approuver'), findsOneWidget);
  });

  test('exports a Z stock PDF with its site and approved count rows', () async {
    final bytes = await buildStockZ({
      'session': {
        'id': '01234567-0123-4000-8000-0123456789ab',
        'session_date': '2026-12-20'
      },
      'warehouse': 'UCCM',
      'lines': [
        {
          'product_name': 'Eau',
          'unit': 'pièce',
          'opening_theoretical': 11,
          'opening_quantity': 10,
          'opening_variance': -1,
          'opening_variance_value_cdf': -100,
          'stock_in': 3,
          'stock_out': 2,
          'adjustments': 0,
          'closing_theoretical': 11,
          'closing_quantity': 9,
          'variance': -2,
          'variance_value_cdf': -200,
        },
      ],
    });
    expect(ascii.decode(bytes.take(4).toList()), '%PDF');
  });
}
