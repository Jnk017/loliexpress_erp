import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/invoice_generation/invoice_generation.dart';
import 'package:loliexpress_erp/presentation/invoice_generation/widgets/invoice_summary_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  final issues = <Map<String, dynamic>>[];
  const lines = [
    {
      'product_id': 'product-1',
      'product_name': 'Eau',
      'quantity': 2,
      'unit': 'Paquet',
      'base_quantity': 24,
      'unit_price': 4100,
      'line_total': 8200
    }
  ];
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
        final endpoint = request.url.pathSegments.last;
        calls.add(endpoint);
        if (endpoint == 'issue_manual_invoice') {
          issues.add(jsonDecode(request.body) as Map<String, dynamic>);
          if (issues.length == 1) {
            return http.Response(
                '{"code":"22023","message":"Validation refusée"}', 400,
                request: request,
                headers: {'content-type': 'application/json'});
          }
        }
        final Object payload = switch (endpoint) {
          'assigned_warehouse' => 'site-1',
          'list_accessible_warehouses' => [
              {'id': 'site-1', 'name': 'ISPT'}
            ],
          'customers' when request.method == 'POST' => {
              'id': 'new-customer',
              'company_name': 'Client pilote',
              'address': '12, avenue du Dépôt, Kinshasa',
              'email': 'client@example.test',
              'phone': '+243 000 000 000',
            },
          'products' => [
              {
                'id': 'product-1',
                'name': 'Eau',
                'sku': 'EAU',
                'unit_price': 375,
                'currency': 'CDF',
                'unit_of_measure': 'Bouteille',
                'inventory_packaging': {
                  'base_unit': 'Bouteille',
                  'packages': {'Paquet': 12}
                },
              }
            ],
          'quote_manual_invoice_lines' => lines,
          'issue_manual_invoice' => {
              'invoice': {
                'id': issues.last['p_request_id'],
                'invoice_number': 'FAC-REAL',
                'invoice_date': '2026-12-14T00:00:00Z',
                'due_date': '2027-01-28T00:00:00Z',
                'currency': 'CDF',
                'subtotal': 8200,
                'total_amount': 8200,
                'payment_mode': 'term',
                'company_presentation': {
                  'company_name': 'LoliExpress',
                  'company_website': 'loliexpress.com',
                  'company_email': 'contact@example.test',
                  'company_slogan': 'Grandir ensemble !',
                  'tax_identifier': 'NIF DÉMO',
                  'rccm': 'RCCM DÉMO',
                  'id_nat': 'ID DÉMO',
                  'payment_instructions': 'Banque · Compte de démonstration',
                }
              },
              'lines': lines,
            },
          'get_document_defaults' => {'default_currency': 'CDF'},
          'invoice_payment_settings' => {
              'enabled_modes': ['cash', 'delivery', 'term'],
              'allowed_days': [15, 45, 90],
              'default_mode': 'term',
              'default_days': 45,
              'terms': {
                'cash': 'Au comptant',
                'delivery': 'À la remise',
                'term': 'Pénalités contractuelles'
              },
            },
          'user_profiles' => {
              'role': 'admin',
              'is_active': true,
              'must_change_password': false,
            },
          'list_orders_to_invoice' => [
              {'id': 'order-1', 'order_number': 'CMD-001', 'currency': 'CDF'}
            ],
          'invoice_open_balances' => [
              {
                'invoice_id': 'invoice-1',
                'currency': 'CDF',
                'outstanding_amount': 340000
              }
            ],
          'invoices' => [
              {'id': 'invoice-1', 'invoice_number': 'FAC-001'}
            ],
          'exchange_rates' => {'rate': 2275},
          _ => [],
        };
        return http.Response(jsonEncode(payload), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    String segment(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': '${segment({'alg': 'HS256'})}.'
          '${segment({'exp': 4102444800})}.signature',
      'token_type': 'bearer',
      'user': {'id': 'user-1', 'app_metadata': {}, 'user_metadata': {}},
    }));
  });
  tearDownAll(() => Supabase.instance.dispose());

  testWidgets(
      'the compact footer stays visible and each shortcut opens its flow',
      (tester) async {
    final output = Platform.environment['INVOICE_CAPTURE'];
    if (output != null) {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final bytes = await File(Platform.environment['INVOICE_CAPTURE_ICONS']!)
            .readAsBytes();
        await (FontLoader('MaterialIcons')
              ..addFont(Future.value(ByteData.sublistView(bytes))))
            .load();
      });
    }
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPadding);
    tester.view.physicalSize = Size(output == null ? 350 : 414, 880);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: boundaryKey,
      child: Sizer(
          builder: (context, orientation, device) => MaterialApp(
                theme: AppTheme.lightTheme,
                debugShowCheckedModeBanner: false,
                home: Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                            builder: (_) => const InvoiceGeneration()),
                      ),
                      child: const Text('Ouvrir la facture'),
                    ),
                  ),
                ),
              )),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ouvrir la facture'));
    await tester.pumpAndSettle();

    final order = find.text('Émettre depuis une commande');
    final payment = find.text('Encaisser une facture');
    final footer = find.byType(InvoiceSummaryWidget);
    expect(order.hitTestable(), findsOneWidget);
    expect(payment.hitTestable(), findsOneWidget);
    expect(
        find.descendant(of: footer, matching: find.bySubtype<FilledButton>()),
        findsOneWidget);
    expect(find.text('Créer la facture').hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(find.text('Créer la facture')).dy,
        lessThan(880 - 24));
    expect(find.text('Envoyer la facture'), findsNothing);
    expect(calls, isNot(contains('exchange_rates')));

    await tester.tap(order);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Commande à facturer'), findsOneWidget);
    expect(find.text('CMD-001'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(payment);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Facture à encaisser'), findsOneWidget);
    expect(find.textContaining('FAC-001'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Convertisseur rapide'));
    await tester.pumpAndSettle();
    expect(find.text('Convertisseur rapide'), findsOneWidget);
    expect(calls, contains('exchange_rates'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Nouveau client'));
    await tester.tap(find.text('Nouveau client'));
    await tester.pumpAndSettle();
    for (final (label, value) in [
      ('Nom de l’entreprise *', 'Client pilote'),
      ('Téléphone *', '0982000000'),
      ('Adresse *', 'Avenue de recette'),
    ]) {
      await tester.enterText(find.widgetWithText(TextFormField, label), value);
    }
    await tester.ensureVisible(find.text('Enregistrer'));
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(find.text('Client pilote'), findsOneWidget);

    final add = find.text('Ajouter un article');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Rechercher un produit'), 'EAU');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Eau'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bouteille'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paquet').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Quantité'), '2');
    await tester.tap(find.text('Confirmer'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 Paquet'), findsOneWidget);
    expect(find.text('8\u202f200 CDF'), findsOneWidget);
    expect(find.text('Partager le PDF'), findsNothing);
    if (output != null) {
      await tester.ensureVisible(order);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary = boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File(output).writeAsBytesSync(bytes.buffer.asUint8List());
        image.dispose();
      });
    }

    final create = find.text('Créer la facture');
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.text('Partager le PDF'), findsNothing);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(issues, hasLength(2));
    expect(issues.first, issues.last);
    expect(issues.last['p_customer_id'], 'new-customer');
    expect(issues.last['p_payload']['expected_total'], 8200);
    expect(issues.last['p_payload']['payment_mode'], 'term');
    expect(issues.last['p_payload']['payment_days'], 45);
    expect(issues.last['p_payload']['items'].single['unit'], 'Paquet');
    expect(issues.last['p_payload']['items'].single['unit_price'], 4100);
    expect(find.text('Facture FAC-REAL créée'), findsOneWidget);
    expect(find.text('Partager le PDF'), findsOneWidget);
    expect(find.text('Imprimer'), findsOneWidget);
    Uint8List? pdf;
    const printing = MethodChannel('net.nfet.printing');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(printing,
        (call) async {
      if (call.method != 'sharePdf') return null;
      final args = call.arguments as Map;
      expect(args['name'], 'FAC-REAL.pdf');
      pdf = args['doc'] as Uint8List;
      return 1;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(printing, null));
    await tester.tap(find.text('Partager le PDF'));
    await tester.pumpAndSettle();
    expect(pdf, isNotNull);
    expect(ascii.decode(pdf!.take(5).toList()), '%PDF-');
    if (output != null) {
      File('${File(output).parent.path}/facture-pilote.pdf')
          .writeAsBytesSync(pdf!);
    }
  });
}
