import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/models/report_period.dart';
import 'package:loliexpress_erp/presentation/financial_dashboard/financial_dashboard.dart';
import 'package:loliexpress_erp/services/financial_dashboard_service.dart';
import 'package:loliexpress_erp/presentation/reports_analytics/widgets/kpi_widget.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  testWidgets(
      'accounting dashboard compares periods, charts net flows and opens tools',
      (tester) async {
    final out = Platform.environment['ACCOUNTING_CAPTURE_DIR'];
    if (out != null) {
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final icons =
            await File(Platform.environment['ACCOUNTING_CAPTURE_ICONS']!)
                .readAsBytes();
        await (FontLoader('MaterialIcons')
              ..addFont(Future.value(ByteData.sublistView(icons))))
            .load();
      });
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize =
        out == null ? const Size(370, 900) : const Size(600, 1250);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    final service = _AccountingFixture();
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        debugShowCheckedModeBanner: false,
        home: FinancialDashboard(service: service),
        routes: {
          '/operation-journal': (_) => Scaffold(
                appBar: AppBar(title: const Text('Journal métier')),
              ),
        },
      ),
    ));
    await tester.pumpAndSettle();
    expect(service.requests, hasLength(2));
    expect(service.requests.where((row) => !row.$3).single.$1.endDate,
        service.requests.where((row) => row.$3).single.$1.startDate);
    expect(find.text('Trésorerie totale'), findsOneWidget);
    expect(find.text('Mobile Money · 0 CDF'), findsOneWidget);
    expect(find.text('Nouvelle opération').hitTestable(), findsOneWidget);
    final chart = tester.widget<LineChart>(find.byType(LineChart));
    expect(chart.data.lineBarsData[2].spots.last.y, -1380500);
    Future<void> capture(String name) async {
      if (out == null) return;
      final boundary = boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        File('$out/$name.png').writeAsBytesSync(bytes.buffer.asUint8List());
        image.dispose();
      });
    }

    await capture('tresorerie');
    final kpis = find.text('Indicateurs · CDF');
    await tester.scrollUntilVisible(kpis, 220);
    await tester.pumpAndSettle();
    expect(find.text('+17,50 %'), findsWidgets);
    final cards = tester.widgetList<KPIWidget>(find.byType(KPIWidget));
    expect(
        cards
            .firstWhere((card) => card.title == 'Revenus nets livrés')
            .isPositive,
        isTrue);
    final dso = cards
        .firstWhere((card) => card.title == 'Délai moyen de paiement (DSO)');
    expect(dso.change, '-31,11 %');
    expect(dso.isPositive, isFalse);
    final definitions = find.byTooltip('Définitions des indicateurs');
    await tester.tap(definitions);
    await tester.pumpAndSettle();
    expect(
        find.textContaining(
            'charges réglées + ristournes encaissées) ÷ revenu net'),
        findsOneWidget);
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    expect(find.text('387\u202f000 CDF'), findsOneWidget);
    expect(find.text('6\u202f000\u202f000 CDF'), findsWidgets);
    await capture('indicateurs');

    final reconcile = find.text('Rapprochement bancaire');
    await tester.scrollUntilVisible(reconcile, 220);
    await tester.pumpAndSettle();
    await tester.tap(reconcile);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Solde du relevé bancaire'),
        '890000');
    await tester.pumpAndSettle();
    expect(find.textContaining('10\u202f000 CDF'), findsOneWidget);
    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Journal des opérations'));
    await tester.pumpAndSettle();
    expect(find.text('Journal métier'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    final overdue = find.text('En retard');
    await tester.scrollUntilVisible(overdue, 240);
    await tester.pumpAndSettle();
    expect(overdue, findsOneWidget);
    final reminder = find.text('Relancer le client');
    await tester.ensureVisible(reminder);
    expect(reminder.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Actions de la facture'), findsOneWidget);
    await capture('creance-en-retard');
    await tester.tap(reminder);
    await tester.pumpAndSettle();
    expect(find.text('Ce client ne dispose pas d’adresse e-mail.'),
        findsOneWidget);

    final usd = find.text('USD');
    await tester.scrollUntilVisible(usd, -350);
    await tester.pumpAndSettle();
    await tester.tap(usd);
    await tester.pumpAndSettle();
    expect(service.requests.last.$2, 'USD');
    expect(find.text('Flux de trésorerie · USD'), findsOneWidget);
  });
}

class _AccountingFixture extends FinancialDashboardService {
  _AccountingFixture()
      : super(
            client: SupabaseClient(
          'https://example.test',
          'test-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ));

  final requests = <(ReportPeriod, String, bool)>[];

  @override
  void subscribe(void Function() onChange) {}

  @override
  Future<Map<String, dynamic>> load(ReportPeriod period, String currency,
      {bool includePosition = true}) async {
    requests.add((period, currency, includePosition));
    if (!includePosition) {
      return {
        'totalRevenue': 3600000,
        'expensesAndPurchases': 5200000,
        'purchases': 5200000,
        'netCashFlow': -1500000,
        'profitMargin': 16,
        'netMargin': 14,
        'paymentDays': 18,
        'recoveryRate': 70
      };
    }
    final span = period.endExclusive.difference(period.start).inDays;
    String day(int index) => period.start
        .add(Duration(days: index))
        .toIso8601String()
        .split('T')
        .first;
    return {
      'accounts': [
        {
          'id': 'c',
          'name': 'Caisse principale',
          'channel': 'cash',
          'currency': 'CDF',
          'balance': 2750000
        },
        {
          'id': 'b',
          'name': 'Compte principal',
          'channel': 'bank_transfer',
          'currency': 'CDF',
          'balance': 900000
        },
        {
          'id': 'm',
          'name': 'Compte mobile',
          'channel': 'mobile_money',
          'currency': 'USD',
          'balance': 150
        },
        {
          'id': 'm-cdf',
          'name': 'Compte mobile CDF',
          'channel': 'mobile_money',
          'currency': 'CDF',
          'balance': 0,
        },
        {
          'id': 'u',
          'name': 'Caisse USD',
          'channel': 'cash',
          'currency': 'USD',
          'balance': 1100
        },
      ],
      'flow': currency == 'USD'
          ? []
          : span < 3
              ? [
                  {'day': day(0), 'incoming': 1819500, 'outgoing': 3200000}
                ]
              : [
                  {'day': day(0), 'incoming': 1500000, 'outgoing': 0},
                  {
                    'day': day((span - 1) ~/ 2),
                    'incoming': 0,
                    'outgoing': 3200000
                  },
                  {'day': day(span - 1), 'incoming': 319500, 'outgoing': 0},
                ],
      'totalRevenue': 4230000,
      'receivables': 387000,
      'expensesAndPurchases': 6000000,
      'purchases': 6000000,
      'totalExpenses': 0,
      'netCashFlow': -1380500,
      'profitMargin': 17.26,
      'netMargin': 17.26,
      'paymentDays': 12.4,
      'recoveryRate': 82,
      'openInvoices': [
        {
          'invoiceNumber': 'FAC-015',
          'customerName': 'Client de recette',
          'amount': 387000,
          'dueDate': period.startDate,
          'daysOverdue': 12
        },
      ],
    };
  }

  @override
  Future<List<Map<String, dynamic>>> journal(
          ReportPeriod period, String currency, int offset) async =>
      [
        {
          'account': 'Compte principal',
          'channel': 'bank_transfer',
          'description': 'Encaissement',
          'occurred_at': period.startDate,
          'reference': 'VIR-011',
          'signed_amount': 50000
        },
      ];
}
