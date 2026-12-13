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
        final Object payload = switch (endpoint) {
          'get_company_settings' => {'default_currency': 'CDF'},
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
    expect(find.text('Partager le PDF').hitTestable(), findsOneWidget);
    expect(find.text('Envoyer la facture'), findsNothing);
    expect(calls, isNot(contains('exchange_rates')));
    if (output != null) {
      await tester.runAsync(() async {
        final boundary = boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File(output).writeAsBytesSync(bytes.buffer.asUint8List());
        image.dispose();
      });
    }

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

    await tester.drag(
        find.byType(SingleChildScrollView).first, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('Partager le PDF').hitTestable(), findsOneWidget);
  });
}
