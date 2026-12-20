import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/cash_sessions/cash_sessions.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final writes = <Map<String, dynamic>>[];
  var status = '';
  var noRegisters = false;
  final today = CashSessions.kinshasaDay(DateTime.now());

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
        final row = {
          'id': 'session-1',
          'warehouse_id': 'site-1',
          'session_date': today,
          'status': status,
        };
        final endpoint = request.url.pathSegments.last;
        final Object? body;
        switch (endpoint) {
          case 'assigned_warehouse':
            body = 'site-1';
          case 'daily_control_sessions':
            body = status.isEmpty ||
                    (request.url.queryParameters['status'] == 'eq.open' &&
                        status != 'open')
                ? []
                : [row];
          case 'list_operational_site_cash':
            body = [
              if (!noRegisters) ...[
                {'id': 'cdf', 'name': 'Caisse principale', 'currency': 'CDF'},
                {'id': 'usd', 'name': 'Caisse devises', 'currency': 'USD'},
              ],
            ];
          case 'daily_control_cash_lines':
            body = [
              {
                'cash_register_id': 'cdf',
                'currency': 'CDF',
                'opening_amount': 100,
                'opening_theoretical': 150,
                'theoretical_amount': 100,
                'closing_amount': 0,
              },
            ];
          case 'submit_daily_control_opening':
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            status = 'pending_opening_approval';
            body = 'session-1';
          case 'submit_daily_control_closing':
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            status = 'pending_closing_approval';
            body = null;
          case 'review_daily_control_closing':
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            status = 'open';
            body = null;
          case 'review_daily_control_opening':
            writes.add(jsonDecode(request.body) as Map<String, dynamic>);
            status = 'open';
            body = null;
          default:
            throw StateError('Unexpected endpoint: $endpoint');
        }
        return http.Response(jsonEncode(body), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
  });

  tearDownAll(() async => Supabase.instance.dispose());

  test('calculates the operating day in Kinshasa', () {
    final before = DateTime.utc(2026, 12, 19, 22, 59);
    final after = DateTime.utc(2026, 12, 19, 23);
    expect(CashSessions.kinshasaDay(before), '2026-12-19');
    expect(CashSessions.kinshasaDay(after), '2026-12-20');
  });

  testWidgets(
      'shows configuration guidance when the scoped site has no register',
      (tester) async {
    noRegisters = true;
    addTearDown(() => noRegisters = false);
    status = '';
    await tester.pumpWidget(const MaterialApp(home: CashSessions()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ouvrir la caisse'));
    await tester.pumpAndSettle();
    expect(find.text('Aucune caisse configurée pour ce site'), findsOneWidget);
    expect(find.textContaining('dans Trésorerie'), findsOneWidget);
  });

  testWidgets('requires both currency counts before submitting for approval',
      (tester) async {
    status = '';
    writes.clear();
    await tester.binding.setSurfaceSize(const Size(480, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: CashSessions()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ouvrir la caisse'));
    await tester.pumpAndSettle();

    final confirmation = find.byType(CheckboxListTile);
    final submit = find.widgetWithText(FilledButton, 'Soumettre au Comptable');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(confirmation.at(0));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(confirmation.at(1));
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(writes.single['p_counts'], {'cdf': [], 'usd': []});
    expect(writes.single['p_site'], 'site-1');
    expect(find.text('Ouverture à approuver'), findsOneWidget);
  });

  testWidgets('reviews the counted balance and approves via the opening RPC',
      (tester) async {
    status = 'pending_opening_approval';
    writes.clear();
    await tester
        .pumpWidget(const MaterialApp(home: CashSessions(review: true)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ouverture à approuver'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Écart'), findsOneWidget);
    await tester.tap(find.text('Approuver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    expect(writes.single, {'p_id': 'session-1', 'p_approve': true});
  });

  testWidgets('submits closing for the existing session registers and reason',
      (tester) async {
    status = 'open';
    writes.clear();
    await tester.binding.setSurfaceSize(const Size(480, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: CashSessions()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clôturer la caisse'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Caisse devises'), findsNothing);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Erreur de saisie').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Soumettre au Comptable'));
    await tester.pumpAndSettle();
    expect(writes.single, {
      'p_id': 'session-1',
      'p_counts': {'cdf': []},
      'p_reason': 'erreur_saisie',
    });
    expect(find.text('Clôture à approuver'), findsOneWidget);
  });

  testWidgets('requires a reason to reject a closing', (tester) async {
    status = 'pending_closing_approval';
    writes.clear();
    await tester
        .pumpWidget(const MaterialApp(home: CashSessions(review: true)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clôture à approuver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rejeter'));
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, 'Confirmer');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'Comptage à reprendre');
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(writes.single, {
      'p_id': 'session-1',
      'p_approve': false,
      'p_reason': 'Comptage à reprendre',
    });
  });
}
