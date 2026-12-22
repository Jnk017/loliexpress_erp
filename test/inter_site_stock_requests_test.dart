import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/stock_sessions/inter_site_stock_requests.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var row = <String, dynamic>{};
  final calls = <(String, Map<String, dynamic>)>[];
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'anon-key',
      httpClient: MockClient((request) async {
        final rpc = request.url.pathSegments.last;
        final result = switch (rpc) {
          'list_inter_site_stock_requests' => [
              {'request': row}
            ],
          'list_inter_site_stock_sites' => [],
          _ => null,
        };
        if (result == null) {
          calls.add((rpc, jsonDecode(request.body) as Map<String, dynamic>));
          return http.Response('', 204, request: request);
        }
        return http.Response(jsonEncode(result), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
  });
  tearDownAll(() async => Supabase.instance.dispose());

  setUp(() {
    calls.clear();
    row = {
      'id': 'stock-request',
      'product': 'Eau',
      'unit': 'bouteille',
      'quantity': 12,
      'source': 'ISPT KIN',
      'destination': 'UCCM',
      'reason': 'Réassort',
    };
  });

  testWidgets('l’alerte sans expéditeur bloque les actions et reste visible',
      (tester) async {
    row.addAll({'status': 'approved', 'missing_shipper': true});
    await tester.pumpWidget(const MaterialApp(home: InterSiteStockRequests()));
    await tester.pumpAndSettle();
    expect(find.textContaining('Aucun expéditeur habilité'), findsOneWidget);
    expect(find.text('Expédier'), findsNothing);
    expect(calls, isEmpty);
  });

  testWidgets('l’expédition envoie exactement la quantité approuvée',
      (tester) async {
    row.addAll({'status': 'approved', 'can_ship': true});
    await tester.pumpWidget(const MaterialApp(home: InterSiteStockRequests()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Expédier'));
    await tester.pumpAndSettle();
    expect(find.text('Quantité approuvée : 12'), findsOneWidget);
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    expect(calls.single.$1, 'ship_inter_site_stock');
    expect(calls.single.$2, {'p_id': 'stock-request', 'p_quantity': 12});
  });
}
