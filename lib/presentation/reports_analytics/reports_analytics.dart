import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/report_format.dart';
import '../../models/report_period.dart';
import '../../services/analytics_pdf_service.dart';
import '../../services/reports_analytics_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_bottom_bar.dart';
import '../../widgets/responsive_card_grid.dart';
import '../../widgets/screen_state_view.dart';
import 'widgets/chart_widget.dart';
import 'widgets/date_range_selector_widget.dart';
import 'widgets/kpi_widget.dart';
import 'widgets/purchases_report_widget.dart';
import 'widgets/report_card_widget.dart';

class ReportsAnalyticsScreen extends StatefulWidget {
  const ReportsAnalyticsScreen({super.key, this.openExport = false});

  final bool openExport;

  @override
  State<ReportsAnalyticsScreen> createState() => _ReportsAnalyticsScreenState();
}

class _ReportsAnalyticsScreenState extends State<ReportsAnalyticsScreen>
    with SingleTickerProviderStateMixin {
  static const _tabs = [
    'Rapports',
    'Ventes',
    'Inventaire',
    'Financier',
    'Clients',
    'Créances',
    'Achats'
  ];
  final _service = ReportsAnalyticsService();
  final _pdf = const AnalyticsPdfService();
  late final TabController _tabsController;
  Timer? _clock;
  bool _loading = true;
  bool _failed = false;
  int _generation = 0;
  DateTime? _updatedAt;
  String _selection = 'Ce mois';
  DateTimeRange? _custom;
  String _currency = 'CDF';
  late ReportPeriod _period;

  Map<String, dynamic> _profit = {};
  Map<String, dynamic> _previous = {};
  Map<String, dynamic> _sales = {};
  Map<String, dynamic> _inventory = {};
  Map<String, dynamic> _customers = {};
  List<Map<String, dynamic>> _aging = [];
  List<Map<String, dynamic>> _warehouseMovements = [];

  @override
  void initState() {
    super.initState();
    _tabsController = TabController(length: _tabs.length, vsync: this);
    _period = ReportPeriod.fromSelection(_selection, DateTime.now());
    _service.initializeRealtimeSubscriptions(() {
      if (mounted) _refresh(showLoading: false);
    });
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _updatedAt != null) setState(() {});
    });
    _refresh().then((_) {
      if (mounted && !_failed && widget.openExport) _showExportOptions();
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _tabsController.dispose();
    _service.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool showLoading = true}) async {
    final generation = ++_generation;
    final period = _period;
    final currency = _currency;
    final previous = period.previous(_selection);
    if (showLoading) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final (
        profit,
        previousProfit,
        sales,
        inventory,
        customers,
        aging,
        warehouses
      ) = await (
        _service.getFinancialMetrics(period, currency: currency),
        _service.getFinancialMetrics(previous, currency: currency),
        _service.getSalesMetrics(period, currency: currency),
        _service.getInventoryMetrics(),
        _service.getCustomerMetrics(period, currency: currency),
        _service.getAgingReport(currency),
        _service.getWarehouseMovements(period),
      ).wait;
      if (!mounted || generation != _generation) return;
      setState(() {
        _profit = profit;
        _previous = previousProfit;
        _sales = sales;
        _inventory = inventory;
        _customers = customers;
        _aging = aging;
        _warehouseMovements = warehouses;
        _updatedAt = DateTime.now();
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _selectPeriod(String selection, {DateTimeRange? custom}) {
    setState(() {
      _selection = selection;
      _custom = custom;
      _period = ReportPeriod.fromSelection(selection, DateTime.now(),
          customRange: custom);
    });
    _refresh();
  }

  Future<void> _customReport() async {
    final selected = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('Rapport personnalisé'),
        children: [
          for (final (index, title) in _tabs.indexed)
            SimpleDialogOption(
                onPressed: () => Navigator.pop(dialog, index),
                child: Text(title)),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
      initialDateRange: _custom,
    );
    if (!mounted || range == null) return;
    _selectPeriod('Personnalisé', custom: range);
    _tabsController.animateTo(selected);
  }

  String get _freshness {
    final last = _updatedAt;
    if (last == null) return 'Chargement des rapports';
    final minutes = DateTime.now().difference(last).inMinutes;
    return minutes < 1
        ? 'Mis à jour à l’instant'
        : 'Mis à jour il y a $minutes min';
  }

  String _money(num? value) => ReportFormat.money(value, _currency);
  num? _metric(String key) => _profit[key] as num?;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: CustomAppBar(
        title: 'Rapports et analyses',
        root: true,
        actions: [
          IconButton(
            tooltip: 'Rapport personnalisé',
            onPressed: _customReport,
            icon: const Icon(Icons.date_range_outlined),
          ),
          IconButton(
            tooltip: 'Exporter le compte de résultat',
            onPressed: _loading || _failed ? null : _showExportOptions,
            icon: const Icon(Icons.file_download_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          DateRangeSelectorWidget(
            selectedRange: _selection,
            customRange: _custom,
            onRangeChanged: _selectPeriod,
            onCustomRangeChanged: (range) =>
                _selectPeriod('Personnalisé', custom: range),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'CDF', label: Text('CDF')),
                    ButtonSegment(value: 'USD', label: Text('USD')),
                  ],
                  style: ButtonStyle(
                    backgroundColor: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.selected)
                            ? AppTheme.loliexpressRed
                            : null),
                    foregroundColor: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.selected)
                            ? Colors.white
                            : colors.onSurface),
                  ),
                  selected: {_currency},
                  onSelectionChanged: (value) {
                    if (value.single == _currency) return;
                    setState(() => _currency = value.single);
                    _refresh();
                  },
                ),
                Text(_freshness, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          TabBar(
            controller: _tabsController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [for (final tab in _tabs) Tab(text: tab)],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _failed
                    ? ScreenStateView.error(
                        message:
                            'Les rapports de cette période sont indisponibles.',
                        onAction: _refresh,
                      )
                    : TabBarView(
                        controller: _tabsController,
                        children: [
                          _overview(),
                          _salesTab(),
                          _inventoryTab(),
                          _financialTab(),
                          _customersTab(),
                          _page([_agingCard(showInvoices: true)]),
                          PurchasesReportWidget(
                              key: ValueKey((_period, _currency)),
                              period: _period,
                              currency: _currency),
                        ],
                      ),
          ),
        ],
      ),
      bottomNavigationBar: const CustomBottomBar(currentIndex: 0),
    );
  }

  Widget _page(List<Widget> children) => RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(16),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            for (final child in children)
              Padding(padding: const EdgeInsets.only(bottom: 12), child: child)
          ],
        ),
      );

  Widget _overview() => _page([
        Text('Indicateurs de la période · $_currency',
            style: Theme.of(context).textTheme.titleLarge),
        const Text(
            'Opérations dans la devise du document. Comparaison avec la période précédente.'),
        ResponsiveCardGrid(
          children: [
            for (final (label, metric, icon) in [
              (
                'Revenu net des marchandises',
                'totalRevenue',
                Icons.receipt_long_outlined
              ),
              (
                'Coût des marchandises vendues',
                'cogs',
                Icons.inventory_2_outlined
              ),
              ('Dépenses', 'totalExpenses', Icons.payments_outlined),
              (
                'Profit net',
                'netProfit',
                Icons.account_balance_wallet_outlined
              ),
            ])
              KPIWidget(
                title: label,
                value: _money(_metric(metric)),
                icon: icon,
                change: ReportFormat.change(
                    _metric(metric), _previous[metric] as num?),
                isPositive: _metric(metric) != null &&
                    _previous[metric] is num &&
                    (metric == 'totalExpenses' || metric == 'cogs'
                        ? _metric(metric)! <= (_previous[metric] as num)
                        : _metric(metric)! >= (_previous[metric] as num)),
              ),
          ],
        ),
        if ((_metric('missing_costs') ?? 0) > 0)
          const Text(
              'Le résultat est indisponible tant que des coûts de sortie ou des taux historiques manquent.'),
        _financialChart(),
      ]);

  Widget _financialChart() => ChartWidget(
        title: 'Composition des opérations · $_currency',
        currency: _currency,
        data: [
          {'label': 'Ventes', 'amount': _metric('sales')},
          {'label': 'Avoirs', 'amount': _metric('credits')},
          {'label': 'Dépenses', 'amount': _metric('totalExpenses')},
        ],
        onDrillDown: (label) => _drillDown(
            label,
            switch (label) {
              'Ventes' => 'sale',
              'Avoirs' => 'credit',
              _ => 'expense',
            }),
      );

  List<(String, String)> _statement() => [
        ('Ventes livrées HT, après remises', _money(_metric('sales'))),
        ('Avoirs sur marchandises', _money(_metric('credits'))),
        ('Revenu net des marchandises', _money(_metric('totalRevenue'))),
        ('Coût des marchandises vendues', _money(_metric('cogs'))),
        ('Marge brute', _money(_metric('grossProfit'))),
        ('Taux de marge brute', ReportFormat.percent(_metric('profitMargin'))),
        ('Dépenses payées', _money(_metric('totalExpenses'))),
        ('Profit net', _money(_metric('netProfit'))),
        ('Taux de marge nette', ReportFormat.percent(_metric('netMargin'))),
      ];

  Widget _financialTab() => _page([
        _financialChart(),
        ReportCardWidget(
          title: 'Compte de résultat',
          subtitle: 'Revenu net − coût des marchandises vendues − dépenses',
          icon: Icons.account_balance_outlined,
          onTap: () => _showDetail('Compte de résultat', _statement(),
              empty: _metric('transaction_count') == 0),
        ),
        ReportCardWidget(
          title: 'Analyse des dépenses',
          subtitle: 'Détail des dépenses payées',
          icon: Icons.payments_outlined,
          onTap: () => _drillDown('Dépenses', 'expense'),
        ),
        _agingCard(),
      ]);

  Widget _salesTab() {
    final categories =
        (_sales['categoryData'] as List? ?? const []).cast<Map>();
    return _page([
      ChartWidget(
          title: 'Commandes par jour · $_currency',
          currency: _currency,
          data: _sales['chartData'] as List? ?? const []),
      ChartWidget(
        title: 'Commandes par catégorie · $_currency',
        currency: _currency,
        data: [
          for (final row in categories)
            {
              'label': ((row['products'] as Map?)?['product_categories']
                      as Map?)?['name'] ??
                  'Sans catégorie',
              'amount': row['line_total'],
            },
        ],
      ),
      ReportCardWidget(
        title: 'Commandes de la période',
        subtitle: 'Montants des commandes, hors annulations',
        icon: Icons.shopping_cart_outlined,
        onTap: () => _showDetail(
            'Commandes de la période',
            [
              ('Commandes', _sales['transactionCount'].toString()),
              ('Montant des commandes', _money(_sales['totalRevenue'] as num?)),
            ],
            empty: _sales['transactionCount'] == 0),
      ),
    ]);
  }

  Widget _inventoryTab() => _page([
        ChartWidget(
          title: 'État des références en stock',
          data: [
            {'label': 'Rupture', 'quantity': _inventory['outOfStock']},
            {'label': 'Stock faible', 'quantity': _inventory['lowStock']},
            {
              'label': 'Stock suffisant',
              'quantity': _inventory['healthyStock']
            },
          ],
        ),
        ReportCardWidget(
          title: 'Performance entrepôt',
          subtitle: 'Nombre de mouvements de stock par dépôt',
          icon: Icons.warehouse_outlined,
          onTap: () => _showDetail(
              'Performance entrepôt',
              [
                for (final row in _warehouseMovements)
                  (row['name'].toString(), '${row['total']} mouvements'),
              ],
              empty: _warehouseMovements.isEmpty),
        ),
      ]);

  Widget _customersTab() => _page([
        ChartWidget(
            title: 'Commandes par client · $_currency',
            currency: _currency,
            data: _customers['topCustomers'] as List? ?? const []),
        ReportCardWidget(
          title: 'Activité clients',
          subtitle: 'Clients actifs et commandes récurrentes',
          icon: Icons.people_outline,
          onTap: () => _showDetail('Activité clients', [
            (
              'Clients actifs accessibles',
              _customers['activeCustomersCount'].toString()
            ),
            (
              'Clients ayant commandé plusieurs fois dans la période',
              _customers['returningCustomers'].toString()
            ),
          ]),
        ),
      ]);

  int _daysPastDue(Map<String, dynamic> row, DateTime now) {
    final due = DateTime.tryParse(row['due_date']?.toString() ?? '');
    if (due == null) return 0;
    const kinshasaOffset = Duration(hours: 1);
    final localDue = due.toUtc().add(kinshasaOffset);
    final localNow = now.toUtc().add(kinshasaOffset);
    return DateTime.utc(localNow.year, localNow.month, localNow.day)
        .difference(DateTime.utc(localDue.year, localDue.month, localDue.day))
        .inDays;
  }

  Widget _agingCard({bool showInvoices = false}) {
    final totals = List<int>.filled(5, 0);
    final now = DateTime.now();
    for (final row in _aging) {
      final days = _daysPastDue(row, now);
      final index = days <= 0
          ? 0
          : days <= 30
              ? 1
              : days <= 60
                  ? 2
                  : days <= 90
                      ? 3
                      : 4;
      totals[index] += ((row['outstanding_amount'] as num) * 100).round();
    }
    const labels = [
      'Non échu',
      '1 à 30 jours',
      '31 à 60 jours',
      '61 à 90 jours',
      'Plus de 90 jours'
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Vieillissement des comptes clients · $_currency',
                style: Theme.of(context).textTheme.titleMedium),
            const Text('Solde actuel, après paiements et avoirs.'),
            if (_aging.isEmpty)
              const _ReportEmpty(
                  message: 'Aucune créance ouverte dans cette devise.')
            else ...[
              for (final (i, name) in labels.indexed)
                ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(name),
                    subtitle: Text(_money(totals[i] / 100))),
              const Divider(),
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Total impayé'),
                  subtitle: Text(_money(
                      totals.fold<int>(0, (sum, value) => sum + value) / 100))),
              if (showInvoices)
                for (final row in _aging)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                        "Échéance du ${ReportFormat.date(row['due_date'])}"),
                    subtitle: Text(_money(row['outstanding_amount'] as num)),
                  ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _drillDown(String label, String kind) => showDialog<void>(
        context: context,
        builder: (_) => _ReportTransactionsDialog(
          title: label,
          kind: kind,
          currency: _currency,
          period: _period,
          service: _service,
          pdf: _pdf,
        ),
      );

  void _showDetail(String title, List<(String, String)> rows,
      {bool empty = false}) {
    final period = _period;
    final currency = _currency;
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: empty
              ? const _ReportEmpty()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final row in rows)
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(row.$1),
                          subtitle: Text(row.$2)),
                  ],
                ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Fermer')),
          FilledButton.icon(
            onPressed:
                empty ? null : () => _exportPdf(title, rows, period, currency),
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: const Text('Exporter PDF'),
          ),
        ],
      ),
    );
  }

  void _showExportOptions() {
    final rows = _statement();
    final period = _period;
    final currency = _currency;
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(sheet);
                  _exportPdf('Compte de résultat', rows, period, currency);
                },
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Exporter PDF'),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(sheet);
                  _exportCsv(rows);
                },
                icon: const Icon(Icons.table_chart_outlined),
                label: const Text('Exporter CSV'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _exportPdf(String title, List<(String, String)> rows,
      ReportPeriod period, String currency) async {
    try {
      final bytes = await _pdf.build(
          title: title, period: period, currency: currency, rows: rows);
      await Printing.sharePdf(
          bytes: bytes, filename: 'rapport_loliexpress.pdf');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Le PDF est indisponible. Réessayez.')),
        );
      }
    }
  }

  Future<void> _exportCsv(List<(String, String)> rows) async {
    String escape(String value) => '"${value.replaceAll('"', '""')}"';
    final csv = [
      'Indicateur,Valeur',
      for (final row in rows) '${escape(row.$1)},${escape(row.$2)}',
    ].join('\r\n');
    await SharePlus.instance.share(ShareParams(files: [
      XFile.fromData(utf8.encode(csv),
          mimeType: 'text/csv', name: 'rapport_loliexpress.csv'),
    ], fileNameOverrides: const [
      'rapport_loliexpress.csv'
    ]));
  }
}

class _ReportEmpty extends StatelessWidget {
  const _ReportEmpty({this.message = 'Aucune donnée pour cette période.'});
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.insert_chart_outlined,
                size: 40,
                color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      );
}

class _ReportTransactionsDialog extends StatefulWidget {
  const _ReportTransactionsDialog({
    required this.title,
    required this.kind,
    required this.currency,
    required this.period,
    required this.service,
    required this.pdf,
  });
  final String title, kind, currency;
  final ReportPeriod period;
  final ReportsAnalyticsService service;
  final AnalyticsPdfService pdf;

  @override
  State<_ReportTransactionsDialog> createState() =>
      _ReportTransactionsDialogState();
}

class _ReportTransactionsDialogState extends State<_ReportTransactionsDialog> {
  final _rows = <Map<String, dynamic>>[];
  bool _loading = false;
  bool _failed = false;
  bool _more = true;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<List<Map<String, dynamic>>> _fetch(int offset) => widget.service
      .getReportTransactions(widget.period, widget.currency, widget.kind,
          offset: offset);

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await _fetch(_rows.length);
      if (mounted) {
        setState(() {
          _rows.addAll(page);
          _more = page.length == 50;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _loading = false;
        });
      }
    }
  }

  String _lineTitle(Map<String, dynamic> row) =>
      "${row['reference'] ?? 'Transaction'} · ${ReportFormat.date(row['occurred_at'])}";
  String _lineValue(Map<String, dynamic> row) =>
      ReportFormat.money(row['amount'] as num?, widget.currency);

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final rows = <Map<String, dynamic>>[];
      for (var offset = 0;; offset += 50) {
        final page = await _fetch(offset);
        if (!mounted) return;
        rows.addAll(page);
        if (page.length < 50) break;
      }
      final bytes = await widget.pdf.build(
        title: widget.title,
        period: widget.period,
        currency: widget.currency,
        rows: [for (final row in rows) (_lineTitle(row), _lineValue(row))],
      );
      if (mounted) {
        await Printing.sharePdf(
            bytes: bytes, filename: 'transactions_loliexpress.pdf');
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Export impossible. Réessayez.')),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('${widget.title} · ${widget.currency}'),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final row in _rows)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_lineTitle(row)),
                  subtitle: Text([row['party'], _lineValue(row)]
                      .whereType<String>()
                      .join(' · ')),
                ),
              if (_loading)
                const LinearProgressIndicator()
              else if (_failed)
                TextButton(
                    onPressed: _load,
                    child: const Text('Chargement impossible · Réessayer'))
              else if (_rows.isEmpty)
                const _ReportEmpty()
              else if (_more)
                TextButton(
                    onPressed: _load,
                    child: const Text('Voir plus de transactions')),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Fermer')),
          FilledButton.icon(
            onPressed: _rows.isEmpty || _exporting ? null : _export,
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: Text(_exporting ? 'Export…' : 'Exporter PDF'),
          ),
        ],
      );
}
