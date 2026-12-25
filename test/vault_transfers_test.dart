import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/vault_transfers/vault_transfers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var roles = <String>{};
  final reads = <String>[];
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
        reads.add(endpoint);
        final Object? result;
        switch (endpoint) {
          case 'daily_control_has_role':
            final params = jsonDecode(request.body) as Map;
            result = (params['p_roles'] as List).any(roles.contains);
          case 'assigned_warehouse':
            result = 'site';
          case 'list_deposit_source_cash':
            result = [
              {
                'id': 'cash',
                'name': 'Caisse du site',
                'currency': 'CDF',
                'available_balance': 100000,
                'accounting_balance': 120000,
                'reserved_balance': 20000,
                'denominations': {'2000000': 5}
              }
            ];
          case 'list_cash_deposit_destinations':
            result = [
              {
                'id': null,
                'destination_type': 'coffre',
                'label': 'Coffre central'
              },
              {
                'id': 'bank',
                'destination_type': 'banque',
                'label': 'Banque du site'
              },
            ];
          case 'list_central_vault_outflow_destinations':
            result = [
              {
                'id': 'bank',
                'destination_type': 'banque',
                'label': 'Banque du site'
              }
            ];
          case 'central_vault_outflows':
            result = [
              {
                'id': 'request',
                'amount': 500,
                'currency': 'CDF',
                'approval_requires_admin': true,
                'initiated_by': 'other',
                'destination_type': 'banque',
              },
            ];
          case 'daily_cash_transfers':
            result = roles.length == 1 &&
                    roles.any(const {'comptable', 'manager', 'admin'}.contains)
                ? [
                    {
                      'id': 'deposit',
                      'amount': 500,
                      'currency': 'CDF',
                      'kind': 'coffre',
                      'initiated_by': 'other',
                      'drawer': {'name': 'Caisse du site'},
                      'deposit_reference': 'B-42',
                    }
                  ]
                : [];
          case 'submit_daily_cash_transfer':
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            result = 'transfer';
          default:
            throw StateError('Unexpected request: $endpoint');
        }
        return http.Response(jsonEncode(result), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
  });
  tearDownAll(() async => Supabase.instance.dispose());

  testWidgets('site manager deposits into the vault without reading balances',
      (tester) async {
    roles = {'site_manager'};
    reads.clear();
    writes.clear();
    await tester.binding.setSurfaceSize(const Size(520, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: VaultTransfers()));
    await tester.pumpAndSettle();
    expect(find.text('Sortie coffre → banque'), findsNothing);
    await tester.tap(find.text('Transfert caisse → coffre'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caisse source'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caisse du site').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Destination'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('coffre · Coffre central').last);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Référence du bordereau'), 'B-42');
    final quantities = find.widgetWithText(TextFormField, 'Qté');
    expect(find.text('Disponibles · 5'), findsOneWidget);
    expect(find.textContaining('Solde comptable'), findsOneWidget);
    expect(find.textContaining('En attente de réception'), findsOneWidget);
    await tester.enterText(quantities.first, '6');
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Confirmer la demande'),
            )
            .onPressed,
        isNull);
    await tester.enterText(quantities.first, '1');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmer la demande'));
    await tester.pumpAndSettle();
    expect(writes.single, containsPair('p_kind', 'coffre'));
    expect(writes.single, containsPair('p_deposit_reference', 'B-42'));
    expect(writes.single, containsPair('p_destination', null));
    expect(reads, isNot(contains('get_central_vault_balances')));
    expect(reads, isNot(contains('bank_accounts')));
  });

  for (final role in ['comptable', 'manager', 'admin']) {
    testWidgets('$role can open the pending deposits queue', (tester) async {
      roles = {role};
      await tester.binding.setSurfaceSize(const Size(520, 1500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: VaultTransfers()));
      await tester.pumpAndSettle();
      expect(find.text('Dépôts à approuver'), findsOneWidget);
      expect(find.textContaining('B-42'), findsOneWidget);
      expect(find.byTooltip('Approuver'), findsWidgets);
    });
  }

  testWidgets(
      'the combined manager and accountant cannot approve an admin-only request',
      (tester) async {
    roles = {'comptable', 'manager'};
    await tester.pumpWidget(const MaterialApp(home: VaultTransfers()));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Validation Super Admin requise'), findsOneWidget);
    expect(find.byTooltip('Approuver'), findsNothing);
    await tester.tap(find.text('Sortie coffre → banque'));
    await tester.pumpAndSettle();
    expect(find.textContaining('validation d’un Super Admin'), findsOneWidget);
  });
}
