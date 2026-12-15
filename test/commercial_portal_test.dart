import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/main_dashboard/main_dashboard.dart';
import 'package:loliexpress_erp/presentation/product_catalog/product_catalog.dart';
import 'package:loliexpress_erp/presentation/sales_order_processing/sales_order_processing.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:loliexpress_erp/widgets/editable_quantity.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final proofPath = Platform.environment['COMMERCIAL_GATE_PROOF'];
  final fixture = proofPath == null
      ? <String, dynamic>{
          'order': {
            'id': 'order-1',
            'order_number': 'ORD-RECETTE-001',
            'total_amount': 750,
          },
          'customer': {
            'id': 'customer-1',
            'company_name': 'Client de recette commerciale',
            'warehouse_id': 'site-a',
          },
          'product': {
            'id': 'product-1',
            'name': 'Aquafina 750 ml',
            'sku': 'EAU',
            'unit_price': 375,
            'unit_of_measure': 'pièce',
            'currency': 'CDF',
            'inventory_stock': [
              {'warehouse_id': 'site-a', 'quantity': 1360},
              {'warehouse_id': 'site-b', 'quantity': 11},
            ],
          },
          'unit_price': 375,
        }
      : jsonDecode(File(proofPath).readAsStringSync()) as Map<String, dynamic>;
  final customer = fixture['customer'] as Map;
  final product = fixture['product'] as Map;
  final order = fixture['order'] as Map;
  final name = customer['company_name'] as String;
  final site = customer['warehouse_id'] as String;
  final productName = product['name'] as String;
  final unit = (product['unit_of_measure'] as String?) ?? 'pièce';
  Map<String, dynamic>? requestOrder;
  Map<String, dynamic>? requestCustomer;
  var defaultsCalls = 0;
  var catalogRequestedStock = false;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        autoRefreshToken: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        final endpoint = request.url.pathSegments.last;
        Object? body;
        switch (endpoint) {
          case 'products':
            catalogRequestedStock |= request.url.queryParameters['select']!
                .contains('inventory_stock');
            body = [product];
          case 'customers':
            if (request.method == 'POST') {
              requestCustomer =
                  jsonDecode(request.body) as Map<String, dynamic>;
              body = {...customer, ...requestCustomer!};
            } else {
              body = requestCustomer == null
                  ? []
                  : [
                      {...customer, ...requestCustomer!}
                    ];
            }
          case 'get_document_defaults':
            defaultsCalls++;
            body = {'default_currency': 'CDF'};
          case 'get_company_settings':
            return http.Response(
                '{"code":"42501","message":"Company settings unavailable"}',
                403);
          case 'assigned_warehouse':
            body = site;
          case 'list_accessible_warehouses':
            body = [
              {'id': site, 'name': 'ISPT KIN'}
            ];
          case 'get_sales_rep_monthly_performance':
            body = {
              'active_customers': requestCustomer == null ? 0 : 1,
              'pending_orders': requestOrder == null ? 0 : 1,
              'first_order': requestOrder != null,
              'totals': {'CDF': 4230000},
              'daily': [
                {
                  'day': DateTime.now().toIso8601String().split('T').first,
                  'currency': 'CDF',
                  'amount': 4230000
                },
              ],
            };
          case 'quote_order_sale_price':
            body = fixture['unit_price'];
          case 'create_order_with_items':
            requestOrder = jsonDecode(request.body) as Map<String, dynamic>;
            body = order;
          default:
            body = [];
        }
        return http.Response(jsonEncode(body), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    String segment(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': '${segment({'alg': 'HS256'})}.${segment({
            'exp': 4102444800
          })}.signature',
      'token_type': 'bearer',
      'user': {'id': 'rep-1'},
    }));
    RoleService.instance.setRole('sales_rep', permissions: {
      'orders.assigned',
      'customers.assigned',
      'catalog.read',
      'stock.read',
    });
  });
  tearDownAll(() async {
    RoleService.instance.setRole(null);
    await Supabase.instance.dispose();
  });

  testWidgets(
      'commercial starts without clients and registers a sale from stock',
      (tester) async {
    final folder = Platform.environment['COMMERCIAL_CAPTURE_DIR'];
    if (folder != null) {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final icons =
            await File(Platform.environment['COMMERCIAL_CAPTURE_ICONS']!)
                .readAsBytes();
        await (FontLoader('MaterialIcons')
              ..addFont(Future.value(ByteData.sublistView(icons))))
            .load();
      });
    }
    tester.view.physicalSize = const Size(480, 990);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: boundaryKey,
      child: Sizer(
          builder: (_, __, ___) => MaterialApp(
                theme: AppTheme.lightTheme,
                debugShowCheckedModeBanner: false,
                home: const MainDashboard(),
                routes: {
                  '/product-catalog': (_) => const ProductCatalog(),
                  '/sales-order-processing': (context) => SalesOrderProcessing(
                        quickCreateCustomer:
                            ModalRoute.of(context)?.settings.arguments ==
                                'nouveau-client',
                      ),
                },
              )),
    ));
    await tester.pumpAndSettle();

    Future<void> capture(String file) async {
      if (folder == null) return;
      final boundary = boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final picture = await boundary.toImage();
        final bytes =
            (await picture.toByteData(format: ui.ImageByteFormat.png))!;
        File('$folder/$file.png').writeAsBytesSync(bytes.buffer.asUint8List());
        picture.dispose();
      });
    }

    expect(find.text('Scanner'), findsNothing);
    final catalogue = find.text('Catalogue').first;
    await tester.ensureVisible(catalogue);
    await tester.tap(catalogue);
    await tester.pumpAndSettle();
    final quantity = (product['inventory_stock'] as List)
        .fold<int>(0, (sum, row) => sum + (row['quantity'] as num).toInt());
    expect(catalogRequestedStock, isTrue);
    expect(find.textContaining('$quantity unités'), findsOneWidget);
    await capture('catalogue');
    await tester.pageBack();
    await tester.pumpAndSettle();

    final quick = find.text('Nouveau client');
    await tester.ensureVisible(quick);
    await tester.pumpAndSettle();
    await tester.tap(quick);
    await tester.pumpAndSettle();
    expect(defaultsCalls, 1);
    expect(find.text('Ajouter un client'), findsOneWidget);
    final fields = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(TextFormField));
    await tester.enterText(fields.at(0), name);
    await tester.enterText(fields.at(1), '0990000000');
    await tester.enterText(fields.at(2), 'Avenue de recette');
    final save = find.text('Enregistrer');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(requestCustomer, containsPair('commercial_id', 'rep-1'));
    expect(requestCustomer, containsPair('warehouse_id', site));
    expect(find.text(name), findsOneWidget);
    final availableProduct = find.text(productName);
    await tester.ensureVisible(availableProduct);
    await tester.tap(availableProduct);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Panier : 1 article'));
    await tester.pumpAndSettle();
    final qty = find.descendant(
        of: find.byType(EditableQuantity), matching: find.byType(TextField));
    await tester.enterText(qty, '2');
    await tester.pumpAndSettle();
    expect(find.text(productName), findsOneWidget);
    await capture('panier');
    final create = find.text('Créer la commande');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(requestOrder, containsPair('p_customer_id', customer['id']));
    expect((requestOrder!['p_items'] as List).single, {
      'product_id': product['id'],
      'quantity': 2,
      'unit': unit,
      'base_units_per_sale_unit': 1,
      'sale_unit_price': fixture['unit_price'],
    });
    expect(
        find.textContaining(order['order_number'] as String), findsOneWidget);
    expect(find.text('Imprimer le bon de commande'), findsOneWidget);
    await capture('commande-enregistree');
  });
}
