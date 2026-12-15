import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:loliexpress_erp/widgets/cash_count_grid.dart';
import 'package:loliexpress_erp/widgets/role_workspace_panel.dart';

void main() {
  testWidgets('combined permissions expose sales, inventory and purchases',
      (tester) async {
    final roles = RoleService.instance;
    roles.setRole(null,
        permissions: {'sales.pos', 'stock.read', 'purchases.receive'});
    addTearDown(() => roles.setRole(null));
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: RoleWorkspacePanel())),
    ));
    expect(find.text('Nouvelle commande'), findsOneWidget);
    expect(find.text('Factures et encaissements'), findsNothing);
    expect(find.text('Stock'), findsOneWidget);
    expect(find.text('Achats et réceptions'), findsOneWidget);
    expect(find.text('Ristournes fournisseurs'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets(
      'cashier counts tender and sees exact change in the order currency',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
          body: SingleChildScrollView(
        child: CashChangePreview(currency: 'USD', due: 13.25),
      )),
    ));
    await tester.tap(find.text('Calculer la monnaie'));
    await tester.pumpAndSettle();
    final first =
        find.byKey(const ValueKey(('Billets et pièces remis', 'USD', 10000)));
    await tester.enterText(first, '1');
    await tester.pumpAndSettle();
    expect(find.text('Monnaie à rendre : 86,75 USD'), findsOneWidget);
  });
}
