import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/routes/app_routes.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  final roles = RoleService.instance;
  tearDown(() => roles.setRole(null));

  test('all audited profile home routes have registered builders', () {
    const scenarios = [
      ('admin', {'security.admin'}, '/admin-dashboard'),
      ('manager', {'sales.backoffice'}, '/main-dashboard'),
      ('site_manager', {'sales.backoffice'}, '/main-dashboard'),
      ('comptable', {'finance.reports', 'personnel.manage'}, '/main-dashboard'),
      ('cashier', {'sales.pos'}, '/main-dashboard'),
      ('warehouse_staff', {'stock.read'}, '/inventory-management'),
      ('sales_rep', {'orders.assigned', 'stock.read'}, '/main-dashboard'),
      ('acheteur', {'purchases.manage'}, '/purchases'),
      ('delivery_agent', {'deliveries.assigned'}, '/delivery-tracking'),
      ('waiter', {'restaurant.pos'}, '/restaurant-pos'),
      ('chef', {'restaurant.kds'}, '/restaurant-kds'),
      ('b2b_customer', {'customer.portal'}, '/customer-portal'),
      ('cashier', {'sales.pos', 'stock.read'}, '/main-dashboard'),
      ('site_manager', {'sales.backoffice', 'sales.pos'}, '/main-dashboard'),
    ];
    for (final (role, permissions, route) in scenarios) {
      roles.setRole(role, permissions: permissions);
      expect(roles.getHomeRoute(), route, reason: role);
      expect(AppRoutes.routes[route], isNotNull, reason: role);
    }
    for (final route in ['/personnel', '/restaurant-management']) {
      expect(AppRoutes.routes[route], isNotNull);
    }
  });

  testWidgets('a document deep link without context offers a return',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Builder(
      builder: AppRoutes.routes[AppRoutes.documentsScreen]!,
    )));
    expect(
        find.text('Ouvrez les documents depuis leur fiche.'), findsOneWidget);
    expect(find.text('Retour'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Restaurant home screens call their own workflows and actions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final requests = <Map<String, dynamic>>[];
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        autoRefreshToken: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        requests.add(body);
        final response = request.url.path.endsWith('/get_restaurant_workflow')
            ? {
                'kitchens': [],
                'recipes': [],
                'tickets': [
                  {
                    'id': 'ticket-1',
                    'table_label': '7',
                    'status': 'ordered',
                    'quantity': 1,
                    'dish': 'Brochette',
                    'kitchen': 'Cuisine ISPT',
                  },
                ],
              }
            : null;
        return http.Response(jsonEncode(response), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(() => Supabase.instance.dispose());
    final output = Platform.environment['PREPROD_CAPTURE'];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(414, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final (role, permission, action, rpcAction) in [
      ('waiter', 'pos', 'Annuler le ticket', 'cancel'),
      ('chef', 'kds', 'Commencer la préparation', 'prepare'),
    ]) {
      roles.setRole(role, permissions: {'restaurant.$permission'});
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
          key: ValueKey(role),
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: Builder(builder: AppRoutes.routes[roles.getHomeRoute()]!),
        ),
      ));
      await tester.pumpAndSettle();
      expect(requests.last, {'p_screen': permission});
      expect(find.text('Table 7'), findsOneWidget);
      expect(
          find.text(role == 'chef'
              ? 'Annuler le ticket'
              : 'Commencer la préparation'),
          findsNothing);
      if (output != null) {
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ImageByteFormat.png);
          File('$output/$role.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(
          requests.any((request) =>
              request['p_id'] == 'ticket-1' &&
              request['p_action'] == rpcAction),
          isTrue);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
