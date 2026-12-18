import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/product_catalog/widgets/product_card_widget.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/date_range_selector_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:loliexpress_erp/widgets/responsive_card_grid.dart';
import 'package:loliexpress_erp/widgets/custom_error_widget.dart';
import 'package:loliexpress_erp/widgets/workspace_action_card.dart';

void main() {
  testWidgets('workspace columns align and reflow with large text',
      (tester) async {
    final first = find.text('Commandes');
    final second = find.text('Rapports de gestion');
    Widget screen(double textScale) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
                child: Align(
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
                      for (final label in [
                        'Achats',
                        'Stock',
                        'Clients',
                        'Catalogue'
                      ])
                        WorkspaceActionCard(
                          label: label,
                          icon: const Icon(Icons.inventory_2_outlined),
                          onPressed: () {},
                        ),
                    ],
                  ),
                ),
              ),
            )),
          ),
        );

    await tester.pumpWidget(screen(1));
    final cards = find.byType(Card);
    expect(tester.getSize(cards.at(0)), tester.getSize(cards.at(1)));
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    for (final row in [2, 4]) {
      expect(
          tester.getTopLeft(cards.at(row)).dy -
              tester.getBottomLeft(cards.at(row - 2)).dy,
          AppTheme.spaceMedium);
    }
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
              onCustomRangeChanged: (_) {},
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final edgeFade = find.byWidgetPredicate((widget) =>
        widget is DecoratedBox &&
        widget.decoration is BoxDecoration &&
        (widget.decoration as BoxDecoration).gradient is LinearGradient);
    expect(edgeFade, findsOneWidget);
    expect(tester.getTopRight(edgeFade).dx, 280);
    final scroll = find.byType(SingleChildScrollView);
    await tester.drag(scroll, const Offset(-340, 0));
    await tester.pumpAndSettle();
    final year = find.text('Cette année');
    await tester.ensureVisible(year);
    await tester.tap(year);
    expect(selected, 'Cette année');
    expect(tester.takeException(), isNull);
  });

  testWidgets('error recovery clears the failing route and starts home routing',
      (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      routes: {
        '/': (_) => const Scaffold(body: Text('Retour sécurisé')),
        '/failing': (_) => const CustomErrorWidget(),
      },
    ));
    expect(find.text('Retour au tableau de bord'), findsNothing);
    navigator.currentState!.pushNamed('/failing');
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('LoliExpress'), findsOneWidget);
    await tester.tap(find.text('Retour au tableau de bord'));
    await tester.pumpAndSettle();
    expect(find.text('Retour sécurisé'), findsOneWidget);
    expect(navigator.currentState!.canPop(), isFalse);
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
                'price': 500.0,
                'packaged_prices': [
                  {
                    'unit': 'Palette',
                    'price': 500000,
                    'currency': 'CDF',
                    'negotiated': true
                  },
                  {
                    'unit': 'Paquet',
                    'price': 4500,
                    'currency': 'CDF',
                    'negotiated': false
                  },
                ],
                'currency': 'CDF',
                'currentStock': 0,
                'minStock': 5,
                'criticalStock': 2,
                'image': 'assets/images/loliexpress_emblem.png',
                'semanticLabel': 'Produit',
              },
              onEdit: () {},
            ),
          ),
        ),
      ),
    ));
    expect(find.text('Rupture · 0 unité'), findsOneWidget);
    expect(
        find.textContaining(
            RegExp(r'^Palette · 500\s000 CDF · Tarif négocié$')),
        findsOneWidget);
    expect(
        find.textContaining(RegExp(r'^Paquet · 4\s500 CDF$')), findsOneWidget);
    expect(find.textContaining('Statut:'), findsNothing);
    final image = find.byType(ClipRRect);
    expect(tester.getSize(image.last), const Size.square(80));
    expect(tester.takeException(), isNull);
  });
}
