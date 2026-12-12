import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/invoice_generation/widgets/invoice_actions_menu.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';

void main() {
  testWidgets('one trigger opens four actions and dispatches after closing',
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

    final trigger = find.text('Créer depuis…');
    final actions = {
      'Émettre depuis une commande': 'order',
      'Encaisser une facture': 'payment',
      'Créditer un article retourné': 'return',
      'Créditer des frais de livraison': 'delivery',
    };
    expect(trigger, findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    for (final entry in actions.entries) {
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(4));
      await tester.tap(find.text(entry.key));
      await tester.pump();
      expect(calls, isNot(contains(entry.value)));
      await tester.pumpAndSettle();
      expect(calls.last, entry.value);
      expect(find.byType(ListTile), findsNothing);
    }
    expect(calls, actions.values.toList());
  });

  testWidgets('the sheet only exposes supplied actions', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InvoiceActionsMenu(
          onIssueFromOrder: () async {},
          onRecordPayment: () async {},
        ),
      ),
    ));
    await tester.tap(find.text('Créer depuis…'));
    await tester.pumpAndSettle();

    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('Créditer un article retourné'), findsNothing);
    expect(find.text('Créditer des frais de livraison'), findsNothing);
  });
}
