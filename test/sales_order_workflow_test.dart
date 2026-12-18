import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/sales_order_processing/sales_order_processing.dart';
import 'package:loliexpress_erp/services/order_print_service.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/widgets/editable_quantity.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic>? orderPayload;
  Map<String, dynamic>? clientPayload;
  const warehouse = 'site-a';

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
        Object? body;
        switch (request.url.path) {
          case '/rest/v1/customers':
            if (request.method == 'POST') {
              clientPayload = jsonDecode(request.body) as Map<String, dynamic>;
              body = {'id': 'new-client', ...clientPayload!};
            } else {
              body = [
                {
                  'id': 'initial-client',
                  'company_name': 'Client initial',
                  'warehouse_id': warehouse
                }
              ];
            }
          case '/rest/v1/products':
            body = [
              {
                'id': 'water',
                'name': 'Aquafina',
                'sku': 'EAU-075',
                'unit_price': 750,
                'unit_of_measure': 'pièce',
                'inventory_packaging': {
                  'base_unit': 'pièce',
                  'packages': {'Paquet': 12, 'Palette': 1680}
                },
                'inventory_stock': [
                  {'warehouse_id': warehouse, 'quantity': 4000}
                ],
              }
            ];
          case '/rest/v1/rpc/get_document_defaults':
            body = {'default_currency': 'CDF'};
          case '/rest/v1/rpc/assigned_warehouse':
            body = warehouse;
          case '/rest/v1/warehouse_locations':
          case '/rest/v1/rpc/list_accessible_warehouses':
            body = [
              {'id': warehouse, 'name': 'ISPT KIN'}
            ];
          case '/rest/v1/rpc/quote_order_sale_price':
            final params = jsonDecode(request.body) as Map;
            body = switch (params['p_unit']) {
              'Palette' => 630000,
              'Paquet' => params['p_customer_id'] == 'new-client' ? 8200 : 4500,
              _ => params['p_customer_id'] == 'new-client' ? 700 : 750,
            };
          case '/rest/v1/rpc/create_order_with_items':
            orderPayload = jsonDecode(request.body) as Map<String, dynamic>;
            body = {'id': 'order', 'order_number': 'ORD-TEST-001'};
          default:
            throw StateError('Unexpected request: ${request.url.path}');
        }
        return http.Response(jsonEncode(body), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    RoleService.instance.setRole('admin', permissions: {
      'customers.full',
      'sales.backoffice',
      'sales.pos',
      'orders.discount',
      'stock.read',
    });
  });

  tearDownAll(() async {
    RoleService.instance.setRole(null);
    await Supabase.instance.dispose();
  });

  testWidgets(
      'requires a client and keeps and requotes the cart when creating another',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(450, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final key = GlobalKey();
    final output = Platform.environment['POS_PRICING_CAPTURE'];
    if (output != null) {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final iconFile = File(Platform.environment['INVOICE_CAPTURE_ICONS']!);
        await (FontLoader('MaterialIcons')
              ..addFont(iconFile.readAsBytes().then(ByteData.sublistView)))
            .load();
      });
    }
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: Sizer(
        builder: (_, __, ___) => MaterialApp(
          theme: AppTheme.lightTheme,
          debugShowCheckedModeBanner: false,
          home: const SalesOrderProcessing(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Étape 1 sur 4 · Client'), findsOneWidget);
    expect(find.text('Aquafina'), findsNothing);

    await tester.enterText(
        find.widgetWithText(TextField, 'Rechercher un client'), 'initial');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Client initial'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Rechercher un produit…'), 'EAU-075');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aquafina'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Changer de client'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nouveau client'));
    await tester.pumpAndSettle();
    final fields = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(TextFormField));
    await tester.enterText(fields.at(0), 'Nouveau commerce');
    await tester.enterText(fields.at(1), '+243999000111');
    await tester.enterText(fields.at(2), '12 avenue UCCM');
    final save = find.text('Enregistrer');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(clientPayload, containsPair('warehouse_id', warehouse));
    expect(find.text('Nouveau commerce'), findsOneWidget);
    await tester.tap(find.text('Panier : 1 article'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('pièce'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paquet').last);
    await tester.pumpAndSettle();
    final quantity = find.descendant(
        of: find.byType(EditableQuantity), matching: find.byType(TextField));
    await tester.enterText(quantity, '2');
    await tester.pumpAndSettle();
    expect(find.text('8200.00 CDF × 2'), findsOneWidget);
    if (output != null) {
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(format: ImageByteFormat.png))!;
        await File(output).writeAsBytes(bytes.buffer.asUint8List());
        image.dispose();
      });
    }

    await tester.enterText(
        find.widgetWithText(TextField, 'Remise (CDF)'), '200');
    await tester.pumpAndSettle();
    final submit = find.text('Créer la commande');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(orderPayload, containsPair('p_customer_id', 'new-client'));
    expect(orderPayload, containsPair('p_discount', 200.0));
    expect((orderPayload!['p_items'] as List).single, {
      'product_id': 'water',
      'quantity': 2,
      'unit': 'Paquet',
      'base_units_per_sale_unit': 12,
      'sale_unit_price': 8200.0,
    });
    expect(find.text('Imprimer le bon de commande'), findsOneWidget);
  });

  testWidgets('keeps distinct packages of the same product in the cart',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(450, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(Sizer(
      builder: (_, __, ___) => MaterialApp(
        theme: AppTheme.lightTheme,
        home: const SalesOrderProcessing(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Rechercher un client'), 'initial');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Client initial'));
    await tester.pumpAndSettle();

    Future<void> addWater() async {
      await tester.enterText(
          find.widgetWithText(TextField, 'Rechercher un produit…'), 'EAU-075');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aquafina').first);
      await tester.pumpAndSettle();
    }

    await addWater();
    await tester.tap(find.text('Panier : 1 article'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('pièce'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Palette').last);
    await tester.pumpAndSettle();
    expect(find.text('630000.00 CDF × 1'), findsOneWidget);

    await tester.tap(find.text('Ajouter des produits'));
    await tester.pumpAndSettle();
    await addWater();
    await tester.tap(find.text('Panier : 2 articles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('pièce'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paquet').last);
    await tester.pumpAndSettle();
    expect(find.text('630000.00 CDF × 1'), findsOneWidget);
    expect(find.text('4500.00 CDF × 1'), findsOneWidget);
    final submit = find.text('Créer la commande');
    await tester.scrollUntilVisible(submit, 240,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(orderPayload!['p_items'], [
      {
        'product_id': 'water',
        'quantity': 1,
        'unit': 'Palette',
        'base_units_per_sale_unit': 1680,
        'sale_unit_price': 630000.0,
      },
      {
        'product_id': 'water',
        'quantity': 1,
        'unit': 'Paquet',
        'base_units_per_sale_unit': 12,
        'sale_unit_price': 4500.0,
      },
    ]);
  });

  test('generates a PDF from persisted lines, quantities and totals', () async {
    final bytes = await const OrderPrintService().buildPdf({
      'order_number': 'ORD-TEST-001',
      'currency': 'CDF',
      'subtotal': 16800,
      'discount_amount': 200,
      'total_amount': 16600,
      'customers': {'company_name': 'Nouveau commerce'},
      'order_items': [
        {
          'products': {'name': 'Aquafina'},
          'sale_unit': 'Paquet',
          'sale_quantity': 2,
          'base_units_per_sale_unit': 12,
          'unit_price': 700,
          'line_total': 16800,
        }
      ],
    });
    expect(utf8.decode(bytes.take(4).toList()), '%PDF');
  });
}
