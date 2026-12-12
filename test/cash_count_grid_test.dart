import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/widgets/cash_count_grid.dart';

void main() {
  testWidgets('accepts note counts and updates the displayed CDF total',
      (tester) async {
    final counts = <int, int>{};
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: StatefulBuilder(
            builder: (context, setState) => CashCountGrid(
              currency: 'CDF',
              counts: counts,
              onChanged: (denomination, count) =>
                  setState(() => counts[denomination] = count),
            ),
          ),
        ),
      ),
    ));

    await tester.enterText(find.byType(TextFormField).first, '10');
    await tester.pump();
    expect(CashCountGrid.total(counts), 20000000);
    expect(find.text('Total ${CashCountGrid.money(200000, 'CDF')}'),
        findsOneWidget);
    expect(CashCountGrid.payload(counts), [
      {'denomination': 20000, 'quantity': 10}
    ]);
  });
}
