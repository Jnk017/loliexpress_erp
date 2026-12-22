import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/admin_dashboard/admin_dashboard.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final reportRequests = <Map<String, dynamic>>[];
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
        Object body = [];
        if (request.url.path.endsWith('/get_admin_total_report')) {
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          reportRequests.add(payload);
          final current = DateTime.parse(payload['p_end'] as String)
                  .difference(DateTime.now())
                  .inDays
                  .abs() <
              2;
          body = {
            'finance': {
              'net_profit_cdf': current ? 340000 : 300000,
              'expenses_cdf': 0,
              'purchase_cost_cdf': 6000000,
              'supplier_rebates_received_cdf': 175000,
            },
            'gross_margin': {
              'net_goods_revenue_cdf': current ? 2340000 : 2000000,
              'net_cost_of_goods_sold_cdf': 2000000,
              'gross_margin_cdf': current ? 340000 : 300000,
            },
          };
        } else if (request.url.path.endsWith('/exchange_rates')) {
          body = {'buyer_rate': 2250, 'seller_rate': 2300};
        } else if (request.url.path.endsWith('/get_workspace_setup_progress')) {
          body = <String, dynamic>{};
        }
        return http.Response(jsonEncode(body), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    RoleService.instance.setRole('admin', permissions: {
      'finance.reports',
      'fx.rates.manage',
      'changes.review',
      'documents.admin',
      'sales.backoffice',
      'stock.read',
      'purchases.manage',
      'finance.expenses.approve',
    });
  });
  tearDownAll(() async {
    RoleService.instance.setRole(null);
    await Supabase.instance.dispose();
  });

  testWidgets('dashboard uses two report periods and exposes the FX action',
      (tester) async {
    final capture = Platform.environment['ADMIN_DASHBOARD_CAPTURE'];
    if (capture != null) {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final bytes = await File(Platform.environment['ADMIN_DASHBOARD_ICONS']!)
            .readAsBytes();
        await (FontLoader('MaterialIcons')
              ..addFont(Future.value(ByteData.sublistView(bytes))))
            .load();
      });
    }
    final boundaryKey = GlobalKey();
    final width =
        double.tryParse(Platform.environment['ADMIN_DASHBOARD_WIDTH'] ?? '') ??
            760;
    tester.view.physicalSize = Size(width, 1480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(RepaintBoundary(
      key: boundaryKey,
      child: Sizer(
        builder: (_, __, ___) => MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: const AdminDashboard(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(reportRequests, hasLength(2));
    expect(reportRequests.map((request) => request['p_start']).toSet(),
        hasLength(2));
    expect(find.text('Résultat net'), findsOneWidget);
    expect(find.textContaining('340\u202f000'), findsWidgets);
    expect(find.text('Synthèse financière'), findsOneWidget);
    expect(find.text('Ventes et Restaurant HT'), findsOneWidget);
    final convert = find.text('Convertir');
    expect(convert, findsOneWidget);
    if (capture != null) {
      final boundary = boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File(capture).writeAsBytesSync(bytes.buffer.asUint8List());
        image.dispose();
      });
    }
    await tester.tap(convert);
    await tester.pumpAndSettle();
    expect(find.text('Acheter des USD'), findsOneWidget);
    expect(find.text('Montant en USD'), findsOneWidget);
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Exporter le PDF'),
      250,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('Exporter le PDF'), findsOneWidget);
  });
}
