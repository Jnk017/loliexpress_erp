import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/product_catalog/widgets/product_card_widget.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/date_range_selector_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:loliexpress_erp/widgets/responsive_card_grid.dart';
import 'package:loliexpress_erp/widgets/workspace_action_card.dart';

void main() {
  testWidgets('workspace columns align and reflow with large text',
      (tester) async {
    final first = find.text('Commandes');
    final second = find.text('Rapports de gestion');
    Widget screen(double textScale) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 300,
                child: MediaQuery(
                  data:
                      MediaQueryData(textScaler: TextScaler.linear(textScale)),
                  child: ResponsiveCardGrid(
                    children: [
                      WorkspaceActionCard(
                        label: 'Commandes',
                        icon: const Icon(Icons.shopping_cart_outlined),
                        onPressed: () {},
                      ),
                      WorkspaceActionCard(
                        label: 'Rapports de gestion',
                        icon: const Icon(Icons.bar_chart_outlined),
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(screen(1));
    final cards = find.byType(Card);
    expect(tester.getSize(cards.at(0)), tester.getSize(cards.at(1)));
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    await tester.pumpWidget(screen(2));
    expect(tester.getTopLeft(first).dx, tester.getTopLeft(second).dx);
    expect(
        tester.getTopLeft(second).dy, greaterThan(tester.getTopLeft(first).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('report periods can scroll and select on a narrow dark screen',
      (tester) async {
    String? selected;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 280,
            child: DateRangeSelectorWidget(
              selectedRange: 'Ce mois',
              onRangeChanged: (range) => selected = range,
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final scroll = find.byType(SingleChildScrollView);
    await tester.drag(scroll, const Offset(-340, 0));
    await tester.pumpAndSettle();
    final year = find.text('Cette année');
    await tester.ensureVisible(year);
    await tester.tap(year);
    expect(selected, 'Cette année');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a product displays one stock badge and a square image region',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 320,
            child: ProductCardWidget(
              product: const {
                'id': 'product-1',
                'name': 'Produit de démonstration',
                'sku': 'DEMO',
                'price': 4500.0,
                'currency': 'CDF',
                'currentStock': 0,
                'minStock': 5,
                'criticalStock': 2,
                'image': 'assets/images/loliexpress_emblem.png',
                'semanticLabel': 'Produit',
              },
              onTap: () {},
              onEdit: () {},
              onDuplicate: () {},
              onViewHistory: () {},
              onToggleLowStockAlert: () {},
            ),
          ),
        ),
      ),
    ));
    expect(find.text('Rupture · 0 unité'), findsOneWidget);
    expect(find.textContaining('Statut:'), findsNothing);
    final image = find.byType(ClipRRect);
    expect(tester.getSize(image.last), const Size.square(80));
    expect(tester.takeException(), isNull);
  });
}
