import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/restaurant/restaurant_recipe_dialog.dart';

void main() {
  testWidgets('editing a recipe preserves the dish and sends base-unit lines',
      (tester) async {
    Map<String, dynamic>? payload;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              payload = await showDialog<Map<String, dynamic>>(
                context: context,
                builder: (_) => const RestaurantRecipeDialog(
                  ingredients: [
                    {'id': 'meat', 'name': 'Viande', 'stock_unit': 'g'},
                  ],
                  recipe: {
                    'dish_id': 'dish',
                    'name': 'Brochette',
                    'price': 4500,
                    'currency': 'CDF',
                    'lines': [
                      {
                        'product_id': 'meat',
                        'quantity': 150,
                        'stock_unit': 'g'
                      },
                    ],
                  },
                ),
              );
            },
            child: const Text('Modifier la recette'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Modifier la recette'));
    await tester.pumpAndSettle();
    expect(find.text('Quantité (g)'), findsOneWidget);
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(payload?['p_dish_id'], 'dish');
    expect(payload?['p_ingredients'], [
      {'product_id': 'meat', 'quantity': 150, 'stock_unit': 'g'},
    ]);
  });
}
