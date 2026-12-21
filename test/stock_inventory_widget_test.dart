import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/inventory_management/inventory_management.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic>? physicalCount;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        autoRefreshToken: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/rpc/record_physical_stock_count')) {
          physicalCount = jsonDecode(request.body) as Map<String, dynamic>;
        }
        final data = switch (request.url.path) {
          '/rest/v1/rpc/list_accessible_warehouses' => [
              {'id': 'a', 'name': 'ISPT KIN', 'is_active': true},
            ],
          '/rest/v1/rpc/is_daily_stock_open' => true,
          '/rest/v1/rpc/list_stock_count_responsibles' => [
              {'id': 'keeper', 'full_name': 'Magasinier test'},
            ],
          '/rest/v1/inventory_stock' => [
              {
                'warehouse_id': 'a',
                'product_id': 'p',
                'quantity': 4000,
                'warehouse_locations': {'name': 'ISPT KIN'},
                'products': {
                  'name': 'Eau',
                  'sku': 'EAU',
                  'unit_of_measure': 'pièce',
                  'inventory_packaging': {
                    'base_unit': 'pièce',
                    'packages': {'Palette': 1680, 'Paquet': 12},
                  },
                },
              },
            ],
          _ => [],
        };
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    RoleService.instance
        .setRole('admin', permissions: {'stock.manage', 'purchases.receive'});
  });

  tearDownAll(() async {
    RoleService.instance.setRole(null);
    await Supabase.instance.dispose();
  });

  testWidgets(
      'warehouse quantities are decomposed and inventory is reachable on a short screen',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 410));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(Sizer(
      builder: (_, __, ___) => MaterialApp(
        theme: AppTheme.darkTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(bottom: 32),
            viewPadding: const EdgeInsets.only(bottom: 32),
          ),
          child: child!,
        ),
        home: const InventoryManagement(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 palettes + 53 paquets + 4 pièces'),
        findsOneWidget);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    final inventory = find.text('Inventaire Physique');
    await tester.ensureVisible(inventory);
    await tester.pumpAndSettle();
    await tester.tap(inventory);
    await tester.pumpAndSettle();

    expect(find.text('Inventaire physique'), findsOneWidget);
    expect(find.text('Entrepôt'), findsOneWidget);
    expect(find.text('Rechercher un produit'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(360, 720));
    await tester.pumpAndSettle();
    final productMenu = find.descendant(
      of: find.byType(DropdownMenu<Map<String, dynamic>>),
      matching: find.byType(IconButton),
    );
    await tester.tap(productMenu.last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Eau · EAU').last);
    await tester.pumpAndSettle();
    expect(find.text('Stock théorique : 2 palettes + 53 paquets + 4 pièces'),
        findsOneWidget);
    final condition =
        find.widgetWithText(DropdownButtonFormField<String>, 'Conditionnement');
    await tester.ensureVisible(condition);
    await tester.tap(condition);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paquet · 12 pièces').last);
    await tester.pumpAndSettle();
    final quantity = find.widgetWithText(TextField, 'Quantité comptée');
    await tester.ensureVisible(quantity);
    await tester.enterText(quantity, '333');
    await tester.pumpAndSettle();
    expect(find.text('Écart : -4 pièces'), findsOneWidget);
    final reason =
        find.widgetWithText(DropdownButtonFormField<String>, 'Motif');
    await tester.ensureVisible(reason);
    await tester.tap(reason);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Casse').last);
    await tester.pumpAndSettle();
    final responsible =
        find.widgetWithText(DropdownButtonFormField<String>, 'Responsable');
    await tester.ensureVisible(responsible);
    await tester.tap(responsible);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Magasinier test').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(physicalCount, containsPair('p_counted_quantity', 3996));
    expect(physicalCount, containsPair('p_reason', 'Casse'));
    expect(physicalCount, containsPair('p_responsible', 'keeper'));
    expect(tester.takeException(), isNull);
  });
}
