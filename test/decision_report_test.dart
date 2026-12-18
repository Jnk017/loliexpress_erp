import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/models/report_period.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/reports_analytics.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/decision_report.dart';
import 'package:loliexpress_erp/services/reports_analytics_service.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
      WidgetTester tester, List<Widget> Function(BuildContext) widgets) async {
    tester.view.physicalSize = Size(700, 1250) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: RepaintBoundary(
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
    expect(find.text('Sans catégorie'), findsOneWidget);
    final category = find.text('Voir les opérations').last;
    await tester.ensureVisible(category);
    await tester.tap(category);
    await tester.pumpAndSettle();
    expect(find.text('Top 5 des produits'), findsOneWidget);
    expect(find.textContaining('CMD-01'), findsOneWidget);
  });

  testWidgets('Restaurant sales remain visible without a sales order',
      (tester) async {
    final report = DecisionReport({
      ...data,
      'orders': <Map<String, dynamic>>[],
      'lines': <Map<String, dynamic>>[],
      'restaurant_sales': [
        {
          'reference': 'INV-2026-00019',
          'date': '2026-12-18T09:29:43Z',
          'amount': 5000,
          'quantity': 1,
          'product': 'Spaghetti',
          'warehouse': 'ISPT KIN · Cuisine',
        },
      ],
    }, 'CDF');
    await show(tester, report.sales);
    expect(find.text('Ventes Restaurant · HT'), findsOneWidget);
    expect(find.text('5\u202f000 CDF'), findsWidgets);
    await tester.tap(find.text('Voir les opérations').first);
    await tester.pumpAndSettle();
    expect(find.text('INV-2026-00019'), findsOneWidget);
    expect(find.textContaining('Spaghetti'), findsOneWidget);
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

  testWidgets('supplier report compares purchases and retains drill-down',
      (tester) async {
    final current = {
      ...data,
      'purchases': [
        {
          'supplier': 'Fournisseur pilote',
          'supplier_id': 's',
          'reference': 'ACH-01',
          'amount': 1120,
          'lead_days': 1
        },
      ]
    };
    final previous = {
      ...data,
      'purchases': [
        {
          'supplier': 'Fournisseur pilote',
          'supplier_id': 's',
          'amount': 1000,
          'lead_days': 2
        },
      ]
    };
    final report = DecisionReport(current, 'CDF', previous: previous);
    await show(tester, report.purchases);
    expect(find.byType(PieChart), findsNothing);
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('+12,00 %'), findsOneWidget);
    expect(
        find.text('−50,00 %').evaluate().isNotEmpty ||
            find.text('-50,00 %').evaluate().isNotEmpty,
        isTrue);
    await tester.tap(find.text('Fournisseur pilote'));
    await tester.pumpAndSettle();
    expect(find.text('ACH-01'), findsOneWidget);
    expect(report.exportRows('Achats').last.$1, 'Fournisseur pilote');
    expect(report.exportRows('Créances').last.$1, contains('FAC-001'));
    expect(report.exportRows('Clients').last.$1, 'Client pilote');
  });

  final capturePath = Platform.environment['DECISION_CAPTURE_DATA'];
  if (capturePath != null) {
    testWidgets('render Gate decision sections for visual review',
        (tester) async {
      final input = jsonDecode(File(capturePath).readAsStringSync()) as Map;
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
      tester.view.physicalSize = const Size(730, 1180);
      addTearDown(tester.view.resetPhysicalSize);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: ReportsAnalyticsScreen(service: _CapturedReports(input)),
        ),
      ));
      await tester.pumpAndSettle();
      for (final (name, title) in [
        ('achats', 'Achats'),
        ('financier', 'Financier')
      ]) {
        final tab = find.widgetWithText(Tab, title);
        await tester.ensureVisible(tab);
        await tester.tap(tab);
        await tester.pumpAndSettle();
        expect(find.byTooltip('Exporter l’onglet actif'), findsOneWidget);
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          File('$out/$name.png').writeAsBytesSync(png.buffer.asUint8List());
          image.dispose();
        });
        await tester.tap(find.byTooltip('Exporter l’onglet actif'));
        await tester.pumpAndSettle();
        expect(find.text('Rapport · $title'), findsOneWidget);
        expect(find.text('Exporter CSV pour Excel'), findsOneWidget);
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
      }
    });
  }
}

class _CapturedReports extends ReportsAnalyticsService {
  _CapturedReports(this.input)
      : super(
          client: SupabaseClient('https://example.test', 'test-key',
              authOptions: const AuthClientOptions(autoRefreshToken: false)),
        );

  final Map input;

  @override
  void initializeRealtimeSubscriptions(VoidCallback onChange) {}

  @override
  Future<Map<String, dynamic>> getDecisionReport(
      ReportPeriod period, String currency) async {
    if (period.start.month != DateTime.now().month) {
      throw StateError('Archive de la période précédente indisponible');
    }
    return Map<String, dynamic>.from(input['decision'] as Map);
  }

  @override
  Future<Map<String, dynamic>> getFinancialMetrics(ReportPeriod period,
      {String currency = 'CDF'}) async {
    if (period.start.month != DateTime.now().month) return {};
    return Map<String, dynamic>.from(input['profit'] as Map);
  }
}
