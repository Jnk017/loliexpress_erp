import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/cod_cash/cod_cash.dart';
import 'package:loliexpress_erp/presentation/vault_transfers/inter_site_transfers.dart';
import 'package:loliexpress_erp/services/daily_z_print_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final writes = <Map<String, dynamic>>[];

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
        final endpoint = request.url.pathSegments.last;
        final Object? response = switch (endpoint) {
          'daily_control_has_role' =>
            (jsonDecode(request.body)['p_roles'] as List).contains('cashier'),
          'list_cash_transfers_to_receive' => ['transfer'],
          'daily_cash_transfers' => [
              {
                'id': 'transfer',
                'amount': 500,
                'currency': 'CDF',
                'status': 'approved'
              },
            ],
          'cod_cash_sessions' => [
              {
                'id': 'cod',
                'currency': 'CDF',
                'session_date': '2026-12-20',
                'status': 'awaiting_handoff',
                'warehouse_id': 'site',
                'declared_amount': 500
              },
            ],
          'list_operational_site_cash' => [
              {'id': 'site-cash', 'name': 'Caisse du site', 'currency': 'CDF'}
            ],
          'receive_daily_cash_transfer_with_notes' ||
          'receive_cod_cash' =>
            null,
          _ => throw StateError('Unexpected request: $endpoint'),
        };
        if (endpoint.startsWith('receive_')) {
          writes.add(jsonDecode(request.body) as Map<String, dynamic>);
        }
        return http.Response(jsonEncode(response), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
  });
  tearDownAll(() async => Supabase.instance.dispose());

  testWidgets('an inter-site shortage needs a reason before declaring it',
      (tester) async {
    writes.clear();
    await tester.binding.setSurfaceSize(const Size(520, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
        const MaterialApp(home: InterSiteTransfers(receiptsOnly: true)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Réceptionner'));
    await tester.pumpAndSettle();
    final quantities = find.widgetWithText(TextFormField, 'Qté');
    await tester.enterText(quantities.at(5), '2');
    await tester.enterText(quantities.at(7), '1');
    await tester.pumpAndSettle();
    final dispute = find.widgetWithText(FilledButton, 'Signaler l’écart');
    expect(tester.widget<FilledButton>(dispute).onPressed, isNull);
    await tester.enterText(
        find.widgetWithText(TextField, 'Motif obligatoire'), 'Écart constaté');
    await tester.pumpAndSettle();
    await tester.tap(dispute);
    await tester.pumpAndSettle();
    expect(writes.single, {
      'p_id': 'transfer',
      'p_notes': [
        {'denomination': 200, 'quantity': 2},
        {'denomination': 50, 'quantity': 1},
      ],
      'p_reason': 'Écart constaté',
    });
  });

  testWidgets('COD receipt submits selected register and dispute reason',
      (tester) async {
    writes.clear();
    await tester.binding.setSurfaceSize(const Size(500, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
        const MaterialApp(home: CodCash(mode: CodCashMode.cashier)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recevoir'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caisse du site').last);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Motif du litige, le cas échéant'),
        'Sac manquant');
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enregistrer la remise ou le litige'));
    await tester.pumpAndSettle();
    expect(writes.single, {
      'p_id': 'cod',
      'p_destination': 'site-cash',
      'p_notes': [],
      'p_dispute': 'Sac manquant',
    });
  });

  test('cash Z exports cash movements on an approved session', () async {
    final bytes = await buildDailyZ({
      'session': {
        'id': '01234567-0123-4000-8000-0123456789ab',
        'session_date': '2026-12-20'
      },
      'warehouse': 'UCCM',
      'lines': [
        {
          'name': 'Caisse CDF',
          'currency': 'CDF',
          'opening_amount': 500,
          'received': 300,
          'paid': 200,
          'transfer_in': 100,
          'transfer_out': 50,
          'theoretical_amount': 650,
          'closing_amount': 600,
          'variance': -50,
          'loss': 50
        }
      ],
    }, cash: true);
    expect(ascii.decode(bytes.take(4).toList()), '%PDF');
  });
}
