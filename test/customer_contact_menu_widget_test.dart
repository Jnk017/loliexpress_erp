import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/sales_order_processing/widgets/customer_info_section.dart';
import 'package:sizer/sizer.dart';

void main() {
  testWidgets('offers email when the test phone is a placeholder',
      (tester) async {
    await tester.pumpWidget(Sizer(
      builder: (context, orientation, screenType) => MaterialApp(
        home: Scaffold(
          body: CustomerInfoSection(
            customerData: const {
              'name': 'Client de recette',
              'phone': '000000000',
              'email': 'client@example.test',
              'tier': 'Standard',
            },
            onExpand: () {},
            isExpanded: false,
          ),
        ),
      ),
    ));

    await tester.tap(find.byTooltip('Message'));
    await tester.pumpAndSettle();

    expect(find.text('Envoyer un e-mail'), findsOneWidget);
    expect(find.text('Envoyer un SMS'), findsNothing);
  });
}
