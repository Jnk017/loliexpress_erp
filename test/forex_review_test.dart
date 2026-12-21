import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:loliexpress_erp/widgets/forex_review.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('manager approves and rejects pending requests from the queue',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final decisions = <String, Map>{};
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
        if (endpoint.endsWith('_forex_cash_request')) {
          final params = jsonDecode(request.body) as Map;
          decisions[params['p_id'] as String] = params;
        }
        final payload = switch (endpoint) {
          'forex_cash_requests' => [
              for (final (id, buy) in [('buy', true), ('sell', false)])
                if (!decisions.containsKey(id))
                  {
                    'id': id,
                    'warehouse_id': 'site',
                    'buy_usd': buy,
                    'usd_amount': 100,
                    'cdf_amount': buy ? 225000 : 230000,
                    'rate': buy ? 2250 : 2300,
                    'received_notes': [
                      {
                        'denomination': buy ? 100 : 20000,
                        'quantity': buy ? 1 : 11
                      },
                      if (!buy) {'denomination': 10000, 'quantity': 1},
                    ],
                    'given_notes': [
                      {
                        'denomination': buy ? 20000 : 100,
                        'quantity': buy ? 11 : 1
                      },
                      if (buy) {'denomination': 5000, 'quantity': 1},
                    ],
                  }
            ],
          'cash_registers' => [
              for (final (id, currency) in [('usd', 'USD'), ('cdf', 'CDF')])
                {
                  'id': id,
                  'name': 'Guichet $currency',
                  'currency': currency,
                  'warehouse_id': 'site',
                  'warehouse_locations': {'name': 'ISPT'}
                },
            ],
          _ => null,
        };
        return http.Response(jsonEncode(payload), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(() => Supabase.instance.dispose());
    final output = Platform.environment['FOREX_CAPTURE'];
    if (output != null) {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final iconFile = File(Platform.environment['FOREX_CAPTURE_ICONS']!);
        await (FontLoader('MaterialIcons')
              ..addFont(iconFile.readAsBytes().then(ByteData.sublistView)))
            .load();
      });
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 860);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        debugShowCheckedModeBanner: false,
        home: const ForexReview(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Achat de dollars'));
    await tester.pumpAndSettle();
    final usdPicker = find.ancestor(
        of: find.text('Caisse USD'),
        matching: find.byType(DropdownButton<Map<String, dynamic>>));
    await tester.ensureVisible(usdPicker);
    await tester.tap(usdPicker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('ISPT · Guichet USD').last);
    await tester.pumpAndSettle();
    final cdfPicker = find.ancestor(
        of: find.text('Caisse CDF du même site'),
        matching: find.byType(DropdownButton<String>));
    await tester.ensureVisible(cdfPicker);
    await tester.tap(cdfPicker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('ISPT · Guichet CDF').last);
    await tester.pumpAndSettle();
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
    await tester.tap(find.text('Approuver'));
    await tester.pumpAndSettle();
    expect(decisions['buy'],
        {'p_id': 'buy', 'p_usd_register': 'usd', 'p_cdf_register': 'cdf'});
    expect(find.text('Achat de dollars'), findsNothing);
    await tester.tap(find.text('Vente de dollars'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rejeter'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Billetage à refaire');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmer le rejet'));
    await tester.pumpAndSettle();
    expect(
        decisions['sell'], {'p_id': 'sell', 'p_reason': 'Billetage à refaire'});
    expect(find.text('Aucune demande en attente.'), findsOneWidget);
  });
}
