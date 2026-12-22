import 'package:loliexpress_erp/services/role_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/user_role_management/widgets/user_card_widget.dart';
import 'package:loliexpress_erp/presentation/user_role_management/widgets/user_stats_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';

void main() {
  for (final hasSiteManager in [false, true]) {
    test(
        'cash and warehouse workspaces coexist with site manager=$hasSiteManager',
        () {
      final roles = RoleService.instance;
      addTearDown(() => roles.setRole(null));
      roles.setRole('warehouse_staff', permissions: {
        'sales.pos',
        'finance.expenses.pay_site_cash',
        'finance.expenses.request',
        'stock.manage',
        'stock.read',
        'invoices.issue_order',
        if (hasSiteManager) 'finance.expenses.approve',
        if (hasSiteManager) 'reports.site',
      });

      expect(roles.canUseCashWorkspace, isTrue);
      expect(roles.canAccess('/inventory-management'), isTrue);
      expect(roles.canAccess('/sales-order-processing'), isTrue);
      expect(roles.canAccess('/invoice-generation'), isTrue);
      expect(roles.canAccess('/expenses'), isTrue);
      expect(roles.usesCashierDashboard, !hasSiteManager);
    });
  }

  testWidgets('compact user card separates editing from account actions',
      (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: SizedBox(
          width: 300,
          child: UserCardWidget(
            user: const {
              'full_name': 'Compte de démonstration',
              'email': 'nom.long@exemple.test',
              'role': 'warehouse_staff',
              'is_active': true,
            },
            onEdit: () => calls.add('edit'),
            onResetPassword: () => calls.add('reset'),
            onToggleStatus: () => calls.add('status'),
          ),
        ),
      ),
    ));

    expect(find.text('Actif'), findsOneWidget);
    expect(find.text('Équipe entrepôt'), findsOneWidget);
    expect(find.text('Réinitialiser le mot de passe'), findsNothing);
    expect(find.text('Désactiver'), findsNothing);
    await tester.tap(find.byTooltip('Modifier'));

    for (final label in ['Réinitialiser le mot de passe', 'Désactiver']) {
      await tester.tap(find.byTooltip('Options du compte'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(calls, ['edit', 'reset', 'status']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('statistics use one progress color and include delivery roles',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: const Scaffold(
        body: UserStatsWidget(statistics: {
          'total_users': 5,
          'active_users': 4,
          'delivery_agent_count': 3,
          'sales_rep_count': 2,
        }),
      ),
    ));

    final scroll = find.byType(ListView);
    await tester.scrollUntilVisible(find.text('Informations clés'), 200,
        scrollable: find.descendant(
          of: scroll,
          matching: find.byType(Scrollable),
        ));
    expect(find.text('Rôle le plus fréquent'), findsOneWidget);
    expect(find.text('Livraison'), findsWidgets);
    final bars = tester.widgetList<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator));
    expect(bars, isNotEmpty);
    for (final bar in bars) {
      expect(bar.color, AppTheme.darkTheme.colorScheme.primary);
    }
    expect(tester.takeException(), isNull);
  });
}
