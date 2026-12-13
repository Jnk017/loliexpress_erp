import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/invoice_generation/widgets/invoice_actions_menu.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';

void main() {
  testWidgets(
      'emission and collection are direct; credits dispatch after closing',
      (tester) async {
    final calls = <String>[];
    Future<void> record(String action) async => calls.add(action);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: InvoiceActionsMenu(
          onIssueFromOrder: () => record('order'),
          onRecordPayment: () => record('payment'),
          onCreditReturnedItem: () => record('return'),
          onCreditDeliveryFee: () => record('delivery'),
        ),
      ),
    ));

    await tester.tap(find.text('Émettre depuis une commande'));
    await tester.tap(find.text('Encaisser une facture'));
    expect(calls, ['order', 'payment']);
    expect(find.byType(ListTile), findsNothing);

    for (final (label, result) in [
      ('Créditer un article retourné', 'return'),
      ('Créditer des frais de livraison', 'delivery'),
    ]) {
      await tester.tap(find.text('Avoirs'));
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(2));
      await tester.tap(find.text(label));
      await tester.pump();
      expect(calls, isNot(contains(result)));
      await tester.pumpAndSettle();
      expect(calls.last, result);
    }
  });

  testWidgets('only authorized shortcuts appear and busy ones cannot be tapped',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InvoiceActionsMenu(
          enabled: false,
          onRecordPayment: () async {},
        ),
      ),
    ));
    expect(find.text('Émettre depuis une commande'), findsNothing);
    expect(find.text('Avoirs'), findsNothing);
    final payment = find.bySubtype<OutlinedButton>();
    expect(tester.widget<OutlinedButton>(payment).onPressed, isNull);
  });
}
