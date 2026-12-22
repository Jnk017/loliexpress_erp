import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/widgets/approvals_hub.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var activeRoles = <String>{};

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
        final Object data;
        if (endpoint == 'daily_control_has_role') {
          final parameters = jsonDecode(request.body) as Map;
          data = (parameters['p_roles'] as List).any(activeRoles.contains);
        } else if (endpoint == 'assigned_warehouse') {
          data = 'site-test';
        } else if (endpoint == 'expenses') {
          data = [
            {'id': 'expense-1', 'category': 'personnel'},
            {'id': 'expense-2', 'category': 'transport'},
          ];
        } else {
          data = [
            {'id': 'request-1'}
          ];
        }
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
  });

  tearDownAll(() async => Supabase.instance.dispose());

  final scenarios = <String, ({Set<String> permissions, Set<String> queues})>{
    'comptable': (
      permissions: {'finance.fx_report', 'fx.requests.review'},
      queues: {
        'Caisse · ouverture et clôture',
        'Stock · ouverture et clôture',
        'Déclarations et remises COD',
        'Coffre et banque',
        'Transferts inter-sites',
        'Transferts inter-sites de stock',
        'Demandes de change',
      }
    ),
    for (final role in ['manager', 'admin'])
      role: (
        permissions: {
          'finance.expenses.approve',
          'changes.review',
          'fx.rates.manage',
          'fx.requests.review'
        },
        queues: {
          'Caisse · ouverture et clôture',
          'Stock · ouverture et clôture',
          'Coffre et banque',
          'Demandes de modification',
          'Demandes de dépense',
          'Demandes de change',
          'Transferts inter-sites',
          'Transferts inter-sites de stock',
          'Tarifs négociés',
        }
      ),
    'site_manager': (
      permissions: {'finance.expenses.approve', 'changes.review.site'},
      queues: {'Demandes de modification', 'Demandes de dépense'}
    ),
    'cashier': (
      permissions: {'finance.expenses.pay_site_cash'},
      queues: {
        'Paiements du personnel · à décaisser',
        'Remises cash COD',
        'Transferts inter-sites · à recevoir'
      }
    ),
  };

  for (final entry in scenarios.entries) {
    testWidgets('shows only the approval queues for ${entry.key}',
        (tester) async {
      activeRoles = {entry.key};
      RoleService.instance
          .setRole(entry.key, permissions: entry.value.permissions);
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: ApprovalsWorkspaceCard()),
      ));
      await tester.pumpAndSettle();
      final title = entry.key == 'cashier' ? 'À traiter' : 'Approbations';
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();

      final titles = tester
          .widgetList<ListTile>(find.byType(ListTile))
          .map((tile) => (tile.title! as Text).data)
          .toSet();
      expect(titles, entry.value.queues);
      expect(find.byType(Chip), findsNWidgets(entry.value.queues.length));
      if (entry.key == 'cashier') {
        expect(find.widgetWithText(Chip, '1'), findsNWidgets(3));
      }
    });
  }
}
