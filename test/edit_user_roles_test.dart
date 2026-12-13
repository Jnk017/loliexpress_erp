import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/user_role_management/widgets/edit_user_dialog.dart';
import 'package:loliexpress_erp/presentation/user_role_management/widgets/user_card_widget.dart';
import 'package:loliexpress_erp/services/user_management_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';

void main() {
  final noLegacyRole = {
    'id': 'user',
    'full_name': 'Profil UAT',
    'email': 'profil.uat@example.test',
    'warehouse_id': 'site',
    'role': null,
    'user_roles': [
      {'role_code': 'cashier'},
    ],
  };

  Future<void> open(
      WidgetTester tester, Map<String, dynamic> user, _EditorService service,
      {GlobalKey? capture}) async {
    tester.view.physicalSize = const Size(480, 870);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(RepaintBoundary(
      key: capture,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: Scaffold(
          appBar: AppBar(title: const Text('Utilisateurs et rôles')),
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Builder(
                builder: (context) => UserCardWidget(
                      user: user,
                      onEdit: () => showDialog<bool>(
                          context: context,
                          builder: (_) =>
                              EditUserDialog(user: user, service: service)),
                      onToggleStatus: () {},
                      onResetPassword: () {},
                    )),
          ),
        ),
      ),
    ));
    await tester.tap(find.byTooltip('Modifier'));
    await tester.pumpAndSettle();
  }

  testWidgets('edits a role without a legacy value and saves an array',
      (tester) async {
    final service = _EditorService();
    await open(tester, noLegacyRole, service);
    expect(tester.takeException(), isNull);
    expect(find.text('Modifier l’utilisateur'), findsOneWidget);
    expect(
        tester
            .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, 'Caissier'))
            .value,
        true);
    final warehouseRole = find.widgetWithText(CheckboxListTile, 'Magasinier');
    await tester.ensureVisible(warehouseRole);
    await tester.tap(warehouseRole);
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(service.savedRoles, ['cashier', 'warehouse_staff']);
    expect(service.primaryRole, 'warehouse_staff');
    expect(service.warehouseIds, ['site']);
  });

  testWidgets('opens an unassigned user and ignores a retired legacy code',
      (tester) async {
    await open(
        tester,
        {
          'id': 'user',
          'role': 'retired_role',
          'user_roles': [],
        },
        _EditorService());
    expect(tester.takeException(), isNull);
    expect(find.text('Modifier l’utilisateur'), findsOneWidget);
    expect(find.text('Aucun rôle attribué'), findsWidgets);
    expect(
        tester
            .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, 'Caissier'))
            .value,
        false);
    expect(find.text('Entrepôt de rattachement'), findsNothing);
  });

  testWidgets('card exposes all assigned roles', (tester) async {
    final user = {
      ...noLegacyRole,
      'user_roles': [
        {'role_code': 'cashier'},
        {'role_code': 'warehouse_staff'}
      ],
    };
    await open(tester, user, _EditorService());
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(find.text('2 rôles'), findsOneWidget);
    expect(find.byTooltip('Caissier, Équipe entrepôt'), findsOneWidget);
  });

  final commercial = {
    ...noLegacyRole,
    'role': 'sales_rep',
    'user_roles': [
      {'role_code': 'sales_rep'}
    ],
    'user_warehouses': [
      {'warehouse_id': 'site'},
      {'warehouse_id': 'second'}
    ],
  };

  testWidgets('commercial keeps several sites and can add another',
      (tester) async {
    final service = _EditorService();
    await open(tester, commercial, service);
    expect(find.text('Entrepôts de rattachement'), findsOneWidget);
    final north = find.widgetWithText(CheckboxListTile, 'Dépôt Nord');
    expect(
        tester
            .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, 'UCCM'))
            .value,
        true);
    await tester.tap(north);
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(service.warehouseIds, ['site', 'second', 'third']);
  });

  testWidgets('accountant uses global scope without site membership',
      (tester) async {
    final service = _EditorService();
    await open(
        tester,
        {
          ...commercial,
          'role': 'comptable',
          'user_roles': [
            {'role_code': 'comptable'}
          ],
        },
        service);
    expect(find.text('Tous les sites (Global)'), findsOneWidget);
    expect(find.text('Entrepôt de rattachement'), findsNothing);
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(service.warehouseIds, isEmpty);
  });

  final capture = Platform.environment['USER_ROLES_CAPTURE'];
  if (capture != null) {
    testWidgets('render the edit dialog with two roles selected',
        (tester) async {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final bytes =
            await File(Platform.environment['USER_ROLES_ICONS']!).readAsBytes();
        await (FontLoader('MaterialIcons')
              ..addFont(Future.value(ByteData.sublistView(bytes))))
            .load();
      });
      final key = GlobalKey();
      await open(tester, noLegacyRole, _EditorService(), capture: key);
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Magasinier'));
      await tester.pumpAndSettle();
      expect(find.text('2 rôles sélectionnés'), findsOneWidget);
      Future<void> saveCapture(String path, GlobalKey boundaryKey) async {
        final boundary = boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          File(path).writeAsBytesSync(png.buffer.asUint8List());
          image.dispose();
        });
      }

      await saveCapture(capture, key);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      final multi = GlobalKey();
      await open(tester, commercial, _EditorService(), capture: multi);
      await saveCapture(capture.replaceFirst('.png', '-commercial.png'), multi);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      final global = GlobalKey();
      await open(
          tester,
          {
            ...commercial,
            'role': 'comptable',
            'user_roles': [
              {'role_code': 'comptable'}
            ],
          },
          _EditorService(),
          capture: global);
      await saveCapture(capture.replaceFirst('.png', '-global.png'), global);
    });
  }
}

class _EditorService implements UserManagementService {
  List<String>? savedRoles;
  String? primaryRole;
  List<String>? warehouseIds;

  @override
  Future<({List<Map<String, dynamic>> roles, List<Map<String, dynamic>> warehouses})>
      getUserEditorOptions() async => (
            roles: [
              {'code': 'cashier', 'label': 'Caissier', 'legacy_role': null},
              {
                'code': 'warehouse_staff',
                'label': 'Magasinier',
                'legacy_role': 'warehouse_staff'
              },
              {
                'code': 'delivery_agent',
                'label': 'Agent de livraison',
                'legacy_role': 'delivery_agent'
              },
              {
                'code': 'acheteur',
                'label': 'Acheteur',
                'legacy_role': 'acheteur'
              },
              {
                'code': 'b2b_customer',
                'label': 'Client B2B',
                'legacy_role': 'b2b_customer'
              },
              {'code': 'manager', 'label': 'Gérant', 'legacy_role': null},
              {'code': 'chef', 'label': 'Chef cuisinier', 'legacy_role': null},
              {'code': 'waiter', 'label': 'Serveur', 'legacy_role': null},
              {
                'code': 'sales_rep',
                'label': 'Délégué commercial',
                'legacy_role': 'sales_rep'
              },
              {
                'code': 'comptable',
                'label': 'Comptable / RH',
                'legacy_role': 'comptable'
              },
              {'code': 'admin', 'label': 'Super admin', 'legacy_role': 'admin'},
            ],
            warehouses: [
              {'id': 'site', 'name': 'ISPT KIN'},
              {'id': 'second', 'name': 'UCCM'},
              {'id': 'third', 'name': 'Dépôt Nord'}
            ],
          );

  @override
  Future<void> updateUser({
    required String userId,
    required String fullName,
    required List<String> roles,
    required String? primaryRole,
    required List<String> warehouseIds,
    String? phone,
    String? companyName,
  }) async {
    savedRoles = roles;
    this.primaryRole = primaryRole;
    this.warehouseIds = warehouseIds;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
