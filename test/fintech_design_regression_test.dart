import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/chart_widget.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/kpi_widget.dart';
import 'package:loliexpress_erp/presentation/settings_configuration/widgets/settings_item_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:sizer/sizer.dart';

void main() {
  testWidgets(
      'report legends use French dates and monetary KPIs stay on one line',
      (tester) async {
    const value = '5 067 000 CDF';
    await tester.pumpWidget(Sizer(
      builder: (_, __, ___) => MaterialApp(
        home: Scaffold(
          body: Column(children: [
            const SizedBox(
              width: 152,
              child: KPIWidget(
                title: 'Revenu',
                value: value,
                isPositive: true,
                icon: Icons.payments_outlined,
              ),
            ),
            const ChartWidget(
              title: 'Ventes',
              data: [
                {'date': '2026-12-12', 'amount': 5067000}
              ],
            ),
          ]),
        ),
      ),
    ));
    expect(find.text('12 Déc. 2026'), findsOneWidget);
    expect(
        find.ancestor(of: find.text(value), matching: find.byType(FittedBox)),
        findsOneWidget);
    expect(tester.widget<Text>(find.text(value)).maxLines, 1);
  });

  testWidgets(
      'settings navigation signals the tap and ruby buttons resist dark mode',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsItemWidget(
          icon: Icons.edit_outlined,
          title: 'Modifier le profil',
          subtitle: 'Coordonnées',
          onTap: () {},
        ),
      ),
    ));
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    expect(
        AppTheme.darkTheme.filledButtonTheme.style?.backgroundColor
            ?.resolve({}),
        AppTheme.loliexpressRed);
    expect(
        AppTheme.darkTheme.elevatedButtonTheme.style?.foregroundColor
            ?.resolve({}),
        Colors.white);
  });
}
