import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/models/report_format.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/decision_report.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/kpi_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';

void main() {
  final data = <String, dynamic>{
    'orders': [
      {
        'reference': 'CMD-01',
        'customer_id': 'c',
        'customer': 'Client pilote',
        'representative': 'Commercial',
        'amount': 1500
      },
      {
        'reference': 'CMD-02',
        'customer_id': 'c',
        'customer': 'Client pilote',
        'representative': 'Commercial',
        'amount': 500
      },
    ],
    'lines': [
      {
        'reference': 'CMD-01',
        'category': 'Sans catégorie',
        'product': 'Eau',
        'amount': 1500
      }
    ],
    'history': <Map<String, dynamic>>[],
    'lifetime': [
      {'amount': 4000}
    ],
    'customers': 1,
    'expenses': <Map<String, dynamic>>[],
    'purchases': <Map<String, dynamic>>[],
    'receivables': [
      {
        'reference': 'FAC-001',
        'customer': 'Client pilote',
        'due_date': '2020-01-02',
        'outstanding_amount': 387000
      }
    ],
    'stock': [
      {
        'product': 'Eau',
        'warehouse': 'ISPT',
        'quantity': 5,
        'reorder_level': 7,
        'value_cdf': null
      }
    ],
    'activity': <Map<String, dynamic>>[],
    'rotation': <Map<String, dynamic>>[],
  };

  Future<void> show(
      WidgetTester tester, List<Widget> Function(BuildContext) widgets,
      {Key? captureKey}) async {
    tester.view.physicalSize = Size(700, 1250) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: RepaintBoundary(
          key: captureKey,
          child: Builder(
              builder: (context) => ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: widgets(context)))),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'sales preserve uncategorized lines and expose their source order',
      (tester) async {
    await show(tester, DecisionReport(data, 'CDF').sales);
    expect(find.text('2\u202f000 CDF'), findsWidgets);
    final category = find.text('Sans catégorie').first;
    await tester.ensureVisible(category);
    await tester.tap(category);
    await tester.pumpAndSettle();
    expect(find.text('Top 5 des produits'), findsOneWidget);
    expect(find.textContaining('CMD-01'), findsOneWidget);
  });

  testWidgets(
      'missing inventory cost is explicit and open dues remain native CDF',
      (tester) async {
    final report = DecisionReport(data, 'CDF');
    await show(tester, report.inventory);
    expect(find.textContaining('Valeur indisponible'), findsOneWidget);
    expect(find.text('0 CDF'), findsNothing);
    await show(tester, report.aging);
    expect(find.text('387\u202f000 CDF'), findsWidgets);
    expect(find.text('Relancer le client'), findsOneWidget);
  });

  final capturePath = Platform.environment['DECISION_CAPTURE_DATA'];
  if (capturePath != null) {
    testWidgets('render Gate decision sections for visual review',
        (tester) async {
      final input = jsonDecode(File(capturePath).readAsStringSync()) as Map;
      final report = DecisionReport(
          Map<String, dynamic>.from(input['decision'] as Map), 'CDF');
      final font = FontLoader('Inter')
        ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'));
      await tester.runAsync(() async {
        await font.load();
        final icons = Platform.environment['DECISION_CAPTURE_ICONS'];
        if (icons != null) {
          final bytes = await File(icons).readAsBytes();
          await (FontLoader('MaterialIcons')
                ..addFont(Future.value(ByteData.sublistView(bytes))))
              .load();
        }
      });
      final out = Platform.environment['DECISION_CAPTURE_DIR']!;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final (name, title, build)
          in <(String, String, List<Widget> Function(BuildContext))>[
        ('ventes', 'Ventes', report.sales),
        ('clients', 'Clients', report.clients),
        ('achats', 'Achats', report.purchases),
        ('inventaire', 'Inventaire', report.inventory),
        ('creances', 'Créances', report.aging),
        (
          'financier',
          'Financier',
          (context) => [
                for (final (key, label) in [
                  ('totalRevenue', 'Revenu net des marchandises'),
                  ('cogs', 'Coût des ventes'),
                  ('netProfit', 'Profit net')
                ])
                  KPIWidget(
                      title: label,
                      value: ReportFormat.money(
                          input['profit'][key] as num?, 'CDF'),
                      icon: Icons.account_balance_outlined,
                      isPositive: true),
                ...report.expenses(context),
              ]
        ),
      ]) {
        final key = GlobalKey();
        await show(
            tester,
            (context) => [
                  Text('Rapports · $title · Décembre 2026 · CDF',
                      style: Theme.of(context).textTheme.headlineSmall),
                  ...build(context)
                ],
            captureKey: key);
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          File('$out/$name.png').writeAsBytesSync(png.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }
}
