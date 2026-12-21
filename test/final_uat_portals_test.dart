import 'package:loliexpress_erp/widgets/workspace_action_card.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/customer_management/widgets/customer_pricing.dart';
import 'package:loliexpress_erp/presentation/main_dashboard/main_dashboard.dart';
import 'package:loliexpress_erp/presentation/product_catalog/product_catalog.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:loliexpress_erp/widgets/treasury_account_form.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  Map<String, dynamic>? opening;
  var emptyCatalog = false;
  Map<String, dynamic>? proposal;
  final priceWrites = <Map<String, dynamic>>[];
  final captures = Platform.environment['UAT_CAPTURES'];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    if (captures != null) {
      await (FontLoader('Inter')
            ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
          .load();
      await (FontLoader('MaterialIcons')
            ..addFont(File(Platform.environment['UAT_CAPTURE_ICONS']!)
                .readAsBytes()
                .then(ByteData.sublistView)))
          .load();
    }
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        final endpoint = request.url.pathSegments.last;
        calls.add(endpoint);
        if (endpoint == 'open_treasury_account') {
          opening = jsonDecode(request.body) as Map<String, dynamic>;
        }
        if (endpoint == 'propose_customer_pricing') {
          final change = jsonDecode(request.body) as Map<String, dynamic>;
          priceWrites.add(change);
          proposal = {
            'id': 'proposal-1',
            'customer_id': change['p_customer_id'],
            'proposed_lines': change['p_lines'],
            'reason': change['p_reason'],
            'status': 'pending_approval',
          };
        }
        if (endpoint == 'approve_customer_pricing_proposal') {
          proposal!['status'] = 'approved';
        }
        final Object? response = switch (endpoint) {
          'customer_pricing_directory' => [
              {
                'customer_id': 'client',
                'pending': proposal?['status'] == 'pending_approval',
                'negotiated_count': proposal?['status'] == 'approved' ? 2 : 0,
                'can_propose': true,
                'can_approve': true,
              }
            ],
          'customer_pricing_proposals' => [if (proposal != null) proposal],
          'list_customer_packaged_prices' => proposal?['status'] == 'approved'
              ? proposal!['proposed_lines']
              : [],
          'propose_customer_pricing' => 'proposal-1',
          'approve_customer_pricing_proposal' => null,
          'get_b2b_packaged_catalog_offers' => [
              {
                'product_id': 'product-1',
                'unit_price': 500,
                'currency': 'CDF',
                'negotiated': false,
                'in_stock': true,
                'packaged_prices': [
                  {
                    'unit': 'Palette',
                    'price': 500000,
                    'currency': 'CDF',
                    'negotiated': true
                  },
                  {
                    'unit': 'Paquet',
                    'price': 4500,
                    'currency': 'CDF',
                    'negotiated': false
                  },
                ],
              },
            ],
          'list_accessible_warehouses' => [
              {'id': 'site-1', 'name': 'ISPT KIN'},
              {'id': 'site-2', 'name': 'UCCM'},
            ],
          'open_treasury_account' => 'account-1',
          'get_cashier_dashboard' => {
              'currencies': [
                {
                  'currency': 'CDF',
                  'received': 225000,
                  'previous': 200000,
                  'balance': 285000,
                  'opening': 60000
                },
                {
                  'currency': 'USD',
                  'received': 100,
                  'previous': 120,
                  'balance': 150,
                  'opening': 50
                },
              ],
              'invoices': 3,
              'forex': 2,
              'recent': [
                {
                  'name': 'Caisse ISPT',
                  'currency': 'CDF',
                  'amount': 225000,
                  'created_at': '2026-12-14T12:00:00Z'
                },
              ],
            },
          'products' when !emptyCatalog => [
              {
                'id': 'product-1',
                'name': 'Eau minérale',
                'sku': 'EAU',
                'currency': 'CDF',
                'unit_price': 500,
                'unit_of_measure': 'Bouteille',
                'inventory_packaging': {
                  'base_unit': 'Bouteille',
                  'packages': {'Palette': 1680, 'Paquet': 12}
                },
                'sale_packaged_prices': {'Palette': 630000, 'Paquet': 4500},
                'inventory_stock': [
                  {'warehouse_id': 'site-1', 'quantity': 24},
                ],
              },
            ],
          _ => [],
        };
        return http.Response(jsonEncode(response), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }),
    );
  });

  tearDown(() {
    calls.clear();
    RoleService.instance.setRole(null);
    emptyCatalog = false;
    proposal = null;
    priceWrites.clear();
  });
  tearDownAll(() => Supabase.instance.dispose());

  Future<void> render(WidgetTester tester, Widget screen, GlobalKey key) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(414, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: Sizer(
          builder: (_, __, ___) => MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: AppTheme.lightTheme,
                home: screen,
              )),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> capture(WidgetTester tester, GlobalKey key, String file) async {
    if (captures == null) return;
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ImageByteFormat.png);
      File('$captures/$file.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('Admin loads the internal catalogue despite the B2B permission',
      (tester) async {
    RoleService.instance.setRole('admin', permissions: {
      'customer.portal',
      'catalog.manage',
      'stock.read',
    });
    final key = GlobalKey();
    await render(tester, const ProductCatalog(), key);
    expect(find.text('Eau minérale'), findsOneWidget);
    expect(find.text('Ajouter un produit'), findsOneWidget);
    expect(find.text('Passer une commande'), findsNothing);
    expect(calls, isNot(contains('get_b2b_packaged_catalog_offers')));
    await capture(tester, key, 'catalogue-admin');
  });

  testWidgets('Admin submits grouped package prices and approves them',
      (tester) async {
    final key = GlobalKey();
    await render(tester,
        const Scaffold(body: CustomerPricing(customerId: 'client')), key);
    expect(find.text('Tarifs catalogue'), findsOneWidget);
    await tester.tap(find.text('Proposer une tarification négociée'));
    await tester.pumpAndSettle();

    Future<void> addLine(String unit, String price) async {
      await tester.tap(find.text('Ajouter un tarif'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextField, 'Rechercher un produit'), 'Eau');
      await tester.tap(find.byTooltip('Rechercher'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Eau minérale'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bouteille'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(unit).last);
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextFormField, 'Prix négocié'), price);
      await tester.tap(find.text('Enregistrer'));
      await tester.pumpAndSettle();
    }

    await addLine('Palette', '500000');
    await addLine('Paquet', '4000');
    await tester.enterText(
        find.widgetWithText(TextField, 'Motif'), 'Accord cadre');
    await tester.tap(find.text('Soumettre la proposition'));
    await tester.pumpAndSettle();
    final lines = priceWrites.single['p_lines'] as List;
    expect(lines.map((line) => line['sale_unit']), ['Palette', 'Paquet']);
    expect(lines.map((line) => line['price']), [500000, 4000]);
    expect(find.text('Proposition en attente'), findsOneWidget);

    await tester.tap(find.text('En attente'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approuver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approuver').last);
    await tester.pumpAndSettle();
    expect(calls, contains('approve_customer_pricing_proposal'));
    expect(find.text('Négociés (2)'), findsOneWidget);
    await capture(tester, key, 'grille-tarifaire-admin');
  });

  testWidgets('B2B catalogue displays the negotiated palette', (tester) async {
    RoleService.instance.setRole('b2b_customer',
        permissions: {'customer.portal', 'compat.b2b_customer'});
    final key = GlobalKey();
    await render(tester, const ProductCatalog(), key);
    expect(calls, contains('get_b2b_packaged_catalog_offers'));
    expect(find.textContaining('Palette ·'), findsOneWidget);
    expect(
        find.textContaining(RegExp(r'^Paquet · 4\s500 CDF$')), findsOneWidget);
    expect(find.textContaining('Tarif négocié'), findsOneWidget);
    await capture(tester, key, 'catalogue-b2b-tarif');
  });

  testWidgets('Admin sees a genuine empty catalogue', (tester) async {
    emptyCatalog = true;
    RoleService.instance.setRole('admin', permissions: {'catalog.manage'});
    await render(tester, const ProductCatalog(), GlobalKey());
    expect(find.text('Aucun produit dans le catalogue'), findsOneWidget);
    expect(find.text('Erreur de chargement'), findsNothing);
  });

  testWidgets(
      'Cashier sees site balances and bottom navigation without approvals',
      (tester) async {
    RoleService.instance.setRole('cashier', permissions: {
      'sales.pos',
      'invoices.manage',
      'customers.manage',
      'fx.counter',
      'finance.expenses.request',
    });
    final key = GlobalKey();
    await render(tester, const MainDashboard(), key);
    expect(calls, contains('get_cashier_dashboard'));
    expect(find.text('Dépenses à approuver'), findsNothing);
    expect(find.text('Ventes'), findsOneWidget);
    expect(find.text('Change et billetage'), findsOneWidget);
    expect(find.text('Nouvelle vente'), findsOneWidget);
    final sale = find.widgetWithText(WorkspaceActionCard, 'Nouvelle vente');
    expect(tester.widget<WorkspaceActionCard>(sale).onPressed, isNotNull);
    expect(find.textContaining('attendez l’approbation du Comptable'),
        findsOneWidget);
    expect(find.text('Sessions de caisse'), findsOneWidget);
    await capture(tester, key, 'tableau-caissier');
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Treasury opening requires a site and submits it to the RPC',
      (tester) async {
    RoleService.instance
        .setRole('comptable', permissions: {'treasury.accounts.open'});
    final key = GlobalKey();
    await render(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                      onPressed: () => showTreasuryAccountForm(context),
                      child: const Text('Ouvrir un compte'),
                    ))),
        key);
    await tester.tap(find.text('Ouvrir un compte'));
    await tester.pumpAndSettle();
    final create = find.widgetWithText(FilledButton, 'Créer le compte');
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.tap(find.text('Entrepôt / Site d’attache'));
    await tester.pumpAndSettle();
    expect(find.text('Global / Tous les sites'), findsOneWidget);
    await tester.tap(find.text('ISPT KIN').last);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Nom du compte'), 'Caisse test');
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Solde d’ouverture'), '42');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await capture(tester, key, 'ouverture-tresorerie');
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(opening?['p_warehouse_id'], 'site-1');
    expect(opening?['p_global'], false);
  });
}
