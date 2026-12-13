import '../personnel/personnel_screen.dart';
import '../restaurant/restaurant_screen.dart';
import '../../widgets/workspace_action_card.dart';
import 'widgets/b2b_support_inbox.dart';
import '../../widgets/master_change_workflow.dart';
import '../../widgets/session_account_action.dart';
import '../reports_analytics/widgets/chart_widget.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../services/admin_report_service.dart';
import '../../services/currency_service.dart';
import '../../services/role_service.dart';
import '../../widgets/custom_bottom_bar.dart';
import '../../widgets/responsive_card_grid.dart';
import '../../theme/app_theme.dart';
import '../../widgets/role_workspace_panel.dart';
import '../../widgets/screen_state_view.dart';
import '../supplier_rebates/supplier_rebates_screen.dart';

class AdminDashboard extends StatefulWidget {
  const AdminDashboard({super.key});

  @override
  State<AdminDashboard> createState() => _AdminDashboardState();
}

class _AdminDashboardState extends State<AdminDashboard> {
  final _reports = AdminReportService.instance;
  final _currency = CurrencyService.instance;
  final _numbers = NumberFormat.decimalPattern('fr')..maximumFractionDigits = 6;
  late DateTimeRange _period;
  late Future<Map<String, dynamic>> _report;
  late Future<List<Map<String, dynamic>>> _insights;
  late Future<({double buyer, double seller})?> _rate;
  bool _editingRate = false;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    final today = DateUtils.dateOnly(DateTime.now());
    _period = DateTimeRange(
      start: DateTime(today.year, today.month),
      end: today,
    );
    _load();
  }

  void _load() {
    final end = _period.end;
    final tomorrow = DateTime(end.year, end.month, end.day + 1);
    _report = _reports.getTotalReport(
      start: _period.start,
      end: tomorrow.subtract(const Duration(microseconds: 1)),
    );
    _insights = _reports.getAiInsights();
    _rate = _currency.loadExchangeQuote();
    // The insights card can mount after its request finishes when it is off-screen.
    _report.then<void>((_) {}, onError: (Object _) {});
    _insights.then<void>((_) {}, onError: (Object _) {});
  }

  Future<void> _refresh() async {
    setState(_load);
    try {
      await Future.wait<Object?>([_report, _insights, _rate]);
    } catch (_) {
      // Each card displays its own error.
    }
  }

  Future<void> _choosePeriod() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: _period,
    );
    if (!mounted || range == null) return;
    setState(() => _period = range);
    await _refresh();
  }

  Future<void> _editRate(({double buyer, double seller})? current) async {
    var buyer = current?.buyer.toString() ?? '',
        seller = current?.seller.toString() ?? '';
    String? error;
    final quote = await showDialog<(double, double)>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('Fixer le taux USD/CDF'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextFormField(
                        initialValue: buyer,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration:
                            const InputDecoration(labelText: 'Taux acheteur'),
                        onChanged: (value) => buyer = value),
                    TextFormField(
                        initialValue: seller,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration:
                            const InputDecoration(labelText: 'Taux vendeur'),
                        onChanged: (value) => seller = value),
                    if (error != null) Text(error!),
                  ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Annuler')),
                    FilledButton(
                        onPressed: () {
                          final a = double.tryParse(
                              buyer.trim().replaceAll(',', '.'));
                          final v = double.tryParse(
                              seller.trim().replaceAll(',', '.'));
                          if (a == null ||
                              v == null ||
                              !a.isFinite ||
                              !v.isFinite ||
                              a <= 0 ||
                              v < a) {
                            update(() => error =
                                'Le taux vendeur doit être supérieur ou égal au taux acheteur positif.');
                            return;
                          }
                          Navigator.pop(context, (a, v));
                        },
                        child: const Text('Enregistrer')),
                  ],
                )));
    if (!mounted || quote == null) return;
    setState(() => _editingRate = true);
    try {
      await _currency.saveExchangeQuote(quote.$1, quote.$2);
      if (!mounted) return;
      _message('Taux acheteur et vendeur enregistrés.');
      await _refresh();
    } catch (_) {
      if (mounted) _message('Les taux n’ont pas pu être enregistrés.');
    } finally {
      if (mounted) setState(() => _editingRate = false);
    }
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _export(Map<String, dynamic> report) async {
    setState(() => _exporting = true);
    try {
      await _reports.exportReportPdf(report);
    } catch (_) {
      if (mounted) _message('Impossible d’exporter le rapport.');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  String _date(DateTime value) => DateFormat('dd/MM/yyyy').format(value);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tableau de bord admin'),
        actions: [
          const SessionAccountAction(),
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      bottomNavigationBar: const CustomBottomBar(currentIndex: 0),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              const MasterChangeReviewTile(),
              const B2bSupportInboxAction(),
              _rateCard(),
              RoleWorkspacePanel(
                additionalCards: [
                  if (RoleService.instance.hasPermission('finance.rebates') ||
                      RoleService.instance.currentRole == UserRole.admin)
                    WorkspaceActionCard(
                      icon: const Icon(Icons.payments_outlined),
                      label: 'Ristournes fournisseurs',
                      onPressed: () async {
                        await Navigator.of(context)
                            .push<void>(MaterialPageRoute(
                          builder: (_) => const SupplierRebatesScreen(),
                        ));
                        if (mounted) await _refresh();
                      },
                    ),
                  if (RoleService.instance.canAccess('/personnel'))
                    WorkspaceActionCard(
                      icon: const Icon(Icons.badge_outlined),
                      label: 'Personnel',
                      onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                              builder: (_) => const PersonnelScreen())),
                    ),
                  if (RoleService.instance.canAccess('/restaurant-management'))
                    WorkspaceActionCard(
                      icon: const Icon(Icons.restaurant_outlined),
                      label: 'Restaurant',
                      onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                              builder: (_) => const RestaurantScreen())),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              _section(
                'Rapport de gestion',
                FutureBuilder<Map<String, dynamic>>(
                  future: _report,
                  builder: (context, snapshot) {
                    final waiting =
                        snapshot.connectionState != ConnectionState.done;
                    final report = waiting ? null : snapshot.data;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                backgroundColor: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                                foregroundColor:
                                    Theme.of(context).colorScheme.onSurface,
                              ),
                              onPressed: _choosePeriod,
                              icon: const Icon(Icons.calendar_month_outlined),
                              label: Text(
                                  '${_date(_period.start)} – ${_date(_period.end)}'),
                            ),
                            if (report != null)
                              TextButton.icon(
                                onPressed:
                                    _exporting ? null : () => _export(report),
                                icon: const Icon(Icons.picture_as_pdf_outlined),
                                label: const Text('Exporter le PDF'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (waiting)
                          const LinearProgressIndicator()
                        else if (report == null)
                          ScreenStateView.error(
                            message:
                                'Le rapport administrateur est indisponible.',
                            onAction: _refresh,
                          )
                        else
                          ..._reportCards(report),
                      ],
                    );
                  },
                ),
                asCard: false,
              ),
              const SizedBox(height: AppTheme.spaceSection),
              _insightCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rateCard() => _section(
        'Taux de change',
        FutureBuilder<({double buyer, double seller})?>(
          future: _rate,
          builder: (context, snapshot) {
            final rate = snapshot.data;
            final busy = snapshot.connectionState != ConnectionState.done;
            return Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (busy)
                  const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2))
                else
                  Text(
                    snapshot.hasError
                        ? 'Taux indisponible'
                        : rate == null
                            ? 'Taux USD/CDF non défini'
                            : 'Acheteur · ${_numbers.format(rate.buyer)} CDF    Vendeur · ${_numbers.format(rate.seller)} CDF',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                if (RoleService.instance.currentRole == UserRole.admin)
                  OutlinedButton.icon(
                    onPressed:
                        busy || _editingRate ? null : () => _editRate(rate),
                    icon: const Icon(Icons.currency_exchange),
                    label: const Text('Fixer le taux'),
                  ),
              ],
            );
          },
        ),
      );

  Widget _insightCard() => _section(
        'Mariel',
        FutureBuilder<List<Map<String, dynamic>>>(
          future: _insights,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (snapshot.hasError)
                  const Text('Analyses indisponibles.')
                else if (snapshot.data?.isEmpty ?? true)
                  const Text('Aucune analyse publiée.')
                else
                  for (final item in snapshot.data!)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.auto_awesome),
                      title: Text(item['title'] as String? ?? 'Analyse'),
                      subtitle: Text(item['description'] as String? ?? ''),
                    ),
                const SizedBox(height: AppTheme.spaceMedium),
                FilledButton.tonalIcon(
                  onPressed: () =>
                      Navigator.pushNamed(context, '/ai-assistant'),
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('Ouvrir Mariel'),
                ),
              ],
            );
          },
        ),
        featured: true,
      );

  List<Widget> _reportCards(Map<String, dynamic> report) {
    final sales = report['sales'] as Map? ?? {};
    final finance = report['finance'] as Map? ?? {};
    final operations = report['operations'] as Map? ?? {};
    final margin = report['gross_margin'] as Map?;
    final marginIncomplete = margin != null &&
        ((margin['missing_costs'] as num? ?? 0) > 0 ||
            (margin['missing_exchange_rates'] as num? ?? 0) > 0);
    final unvaluedStock = operations['stock_unvalued_positions'] as num? ?? 0;
    final daily =
        List<Map<String, dynamic>>.from(sales['daily'] as List? ?? []);
    return [
      _metrics('Sur la période sélectionnée', [
        ('Ventes', sales['revenue_cdf'], Icons.sell_outlined),
        ('Résultat net', finance['net_profit_cdf'], Icons.trending_up),
        ('Dépenses', finance['expenses_cdf'], Icons.receipt_long_outlined),
        ('Achats', finance['purchase_cost_cdf'], Icons.shopping_bag_outlined),
        if (finance.containsKey('supplier_rebates_received_cdf'))
          (
            'Ristournes encaissées',
            finance['supplier_rebates_received_cdf'],
            Icons.payments_outlined
          ),
      ]),
      const SizedBox(height: 16),
      if (margin != null) ...[
        _metrics('Marge brute sur marchandises', [
          (
            'Ventes livrées nettes HT',
            margin['net_goods_revenue_cdf'],
            Icons.receipt_long_outlined
          ),
          (
            'Coût des marchandises vendues',
            margin['net_cost_of_goods_sold_cdf'],
            Icons.inventory_2_outlined
          ),
          ('Marge brute', margin['gross_margin_cdf'], Icons.trending_up),
        ]),
        if (marginIncomplete)
          const Padding(
            padding: EdgeInsets.only(top: AppTheme.spaceSmall),
            child: Text(
                'Marge indisponible : des coûts de sortie ou des taux de change d’origine manquent.'),
          ),
        const SizedBox(height: AppTheme.spaceLarge),
      ],
      _metrics('Situation actuelle', [
        ('Créances', operations['receivables_cdf'], Icons.pending_actions),
        (
          'Valeur du stock',
          operations['stock_value_cdf'],
          Icons.inventory_2_outlined
        ),
        ('Caisse', operations['cash_balance_cdf'], Icons.point_of_sale),
        (
          'Banques',
          operations['bank_balance_cdf'],
          Icons.account_balance_outlined
        ),
      ]),
      if (unvaluedStock > 0)
        const Padding(
          padding: EdgeInsets.only(top: AppTheme.spaceSmall),
          child: Text(
              'La valeur totale du stock est indisponible tant que certains coûts d’ouverture manquent.'),
        ),
      const SizedBox(height: 16),
      _section(
        'Évolution des ventes',
        daily.isEmpty
            ? const Text('Aucune vente sur cette période.')
            : _salesChart(daily),
      ),
    ];
  }

  Widget _section(
    String title,
    Widget child, {
    bool asCard = true,
    bool featured = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (featured)
          Row(
            children: [
              Icon(Icons.auto_awesome_outlined,
                  color: colors.primary, size: 22),
              const SizedBox(width: AppTheme.spaceSmall),
              Expanded(child: Text(title, style: theme.textTheme.titleLarge)),
            ],
          )
        else
          Text(title, style: theme.textTheme.titleLarge),
        const SizedBox(height: AppTheme.spaceMedium),
        child,
      ],
    );
    if (!asCard) return content;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: featured
              ? LinearGradient(
                  colors: [
                    Color.alphaBlend(
                        colors.primary.withValues(alpha: 0.08), colors.surface),
                    colors.surface,
                  ],
                )
              : null,
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.spaceLarge),
          child: content,
        ),
      ),
    );
  }

  Widget _metrics(String title, List<(String, Object?, IconData)> entries) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppTheme.spaceMedium),
        ResponsiveCardGrid(
          maxColumns: 4,
          children: [
            for (final (label, amount, icon) in entries)
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(AppTheme.spaceLarge),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(icon, color: colors.onSurfaceVariant, size: 20),
                      const SizedBox(height: AppTheme.spaceMedium),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          amount is num
                              ? '${_numbers.format(amount)} CDF'
                              : '—',
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.titleLarge?.copyWith(
                            height: 1.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(height: AppTheme.spaceSmall),
                      Text(label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          )),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _salesChart(List<Map<String, dynamic>> daily) => ChartWidget(
        title: 'Répartition des ventes par jour (CDF)',
        data: [
          for (final row in daily)
            {'date': row['day'], 'amount': row['revenue_cdf']}
        ],
      );
}
