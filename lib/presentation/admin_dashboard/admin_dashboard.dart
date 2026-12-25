import '../stock_sessions/stock_sessions.dart';
import '../cash_sessions/cash_sessions.dart';
import '../../widgets/workspace_action_card.dart';
import '../../widgets/approvals_hub.dart';
import '../vault_transfers/vault_transfers.dart';
import 'widgets/b2b_support_inbox.dart';
import '../../widgets/session_account_action.dart';
import '../reports_analytics/widgets/chart_widget.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/admin_report_service.dart';
import '../../models/report_format.dart';
import '../../models/report_period.dart';
import '../../widgets/forex_action.dart';
import '../../services/currency_service.dart';
import '../../services/role_service.dart';
import '../../widgets/responsive_card_grid.dart';
import '../../theme/app_theme.dart';
import '../../widgets/role_workspace_panel.dart';
import '../../widgets/screen_state_view.dart';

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
  late Future<List<dynamic>> _vault;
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
    _report = _reports.getDashboardReport(
      ReportPeriod.fromSelection(
        'Personnalisé',
        _period.start,
        customRange: _period,
      ),
    );
    _rate = _currency.loadExchangeQuote();
    _vault = _loadVault();
    _report.then<void>((_) {}, onError: (Object _) {});
    _vault.then<void>((_) {}, onError: (Object _) {});
  }

  Future<List<dynamic>> _loadVault() async {
    try {
      return await Supabase.instance.client.rpc('get_central_vault_balances')
          as List;
    } on PostgrestException catch (error) {
      if (error.code == '42501') return [];
      rethrow;
    }
  }

  Future<void> _refresh() async {
    setState(_load);
    try {
      await Future.wait<Object?>([_report, _rate, _vault]);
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
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: buyer,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Taux acheteur'),
                onChanged: (value) => buyer = value,
              ),
              TextFormField(
                initialValue: seller,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Taux vendeur'),
                onChanged: (value) => seller = value,
              ),
              if (error != null) Text(error!),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () {
                final a = double.tryParse(buyer.trim().replaceAll(',', '.'));
                final v = double.tryParse(seller.trim().replaceAll(',', '.'));
                if (a == null ||
                    v == null ||
                    !a.isFinite ||
                    !v.isFinite ||
                    a <= 0 ||
                    v < a) {
                  update(
                    () => error =
                        'Le taux vendeur doit être supérieur ou égal au taux acheteur positif.',
                  );
                  return;
                }
                Navigator.pop(context, (a, v));
              },
              child: const Text('Enregistrer'),
            ),
          ],
        ),
      ),
    );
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
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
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
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              FutureBuilder<Map<String, dynamic>>(
                future: _report,
                builder: (context, snapshot) {
                  final report = snapshot.data;
                  if (report == null) return const SizedBox.shrink();
                  final operations = report['operations'] as Map? ?? {};
                  final finance = report['finance'] as Map? ?? {};
                  final margin = report['gross_margin'] as Map? ?? {};
                  return _metrics('Synthèse financière', [
                    (
                      'Caisse · solde comptable',
                      operations['cash_balance_cdf'],
                      Icons.point_of_sale,
                    ),
                    if (operations['cash_reserved_cdf'] != null)
                      (
                        'Caisse · réservé',
                        operations['cash_reserved_cdf'],
                        Icons.pending_actions
                      ),
                    if (operations['cash_available_cdf'] != null)
                      (
                        'Caisse · disponible',
                        operations['cash_available_cdf'],
                        Icons.account_balance_wallet_outlined
                      ),
                    (
                      'Banques',
                      operations['bank_balance_cdf'],
                      Icons.account_balance_outlined,
                    ),
                    (
                      'Créances',
                      operations['receivables_cdf'],
                      Icons.pending_actions,
                    ),
                    (
                      'Résultat net',
                      finance['net_profit_cdf'],
                      Icons.trending_up,
                    ),
                    (
                      'Ventes et Restaurant HT',
                      margin['net_goods_revenue_cdf'],
                      Icons.sell_outlined,
                    ),
                    (
                      'Coût des marchandises vendues',
                      margin['net_cost_of_goods_sold_cdf'],
                      Icons.inventory_2_outlined,
                    ),
                    (
                      'Marge brute',
                      margin['gross_margin_cdf'],
                      Icons.trending_up,
                    ),
                  ]);
                },
              ),
              FutureBuilder<List<dynamic>>(
                future: _vault,
                builder: (context, snapshot) {
                  final accounts = snapshot.data;
                  if (accounts == null || accounts.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.lock_outline),
                      title: const Text('Coffre central'),
                      subtitle: Text(accounts
                          .map((account) => ReportFormat.money(
                              account['balance'] as num?,
                              account['currency'] as String))
                          .join(' · ')),
                    ),
                  );
                },
              ),
              _rateCard(),
              RoleWorkspacePanel(
                grouped: true,
                additionalCards: [
                  const ApprovalsWorkspaceCard(),
                  const VaultAccessButton(labeled: true),
                  WorkspaceActionCard(
                    label: 'Sessions de caisse · tous les sites',
                    icon: const Icon(Icons.point_of_sale_outlined),
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const CashSessions(allSites: true),
                      ),
                    ),
                  ),
                  WorkspaceActionCard(
                    label: 'Sessions de stock · tous les sites',
                    icon: const Icon(Icons.inventory_2_outlined),
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const StockSessions(allSites: true),
                      ),
                    ),
                  ),
                  if (RoleService.instance.hasPermission('documents.admin'))
                    const B2bSupportInboxAction(),
                ],
              ),
              const SizedBox(height: 12),
              _insightCard(),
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
                                backgroundColor: Theme.of(
                                  context,
                                ).colorScheme.surfaceContainerHighest,
                                foregroundColor: Theme.of(
                                  context,
                                ).colorScheme.onSurface,
                              ),
                              onPressed: _choosePeriod,
                              icon: const Icon(Icons.calendar_month_outlined),
                              label: Text(
                                '${_date(_period.start)} – ${_date(_period.end)}',
                              ),
                            ),
                            if (report != null)
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppTheme.loliexpressRed,
                                  foregroundColor: Colors.white,
                                ),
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
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      snapshot.hasError
                          ? 'Taux indisponible'
                          : rate == null
                              ? 'Taux USD/CDF non défini'
                              : 'Acheteur · ${_numbers.format(rate.buyer)} CDF    Vendeur · ${_numbers.format(rate.seller)} CDF',
                      style: Theme.of(context).textTheme.bodyMedium,
                      maxLines: 1,
                    ),
                  ),
                if (RoleService.instance.hasPermission('fx.rates.manage'))
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: busy || _editingRate
                              ? null
                              : () => _editRate(rate),
                          child: const Text('Fixer le taux'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.loliexpressRed,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.swap_horiz),
                          label: const Text('Convertir'),
                          onPressed: busy || rate == null
                              ? null
                              : () async {
                                  if (await showCashExchangeDialog(
                                            context,
                                            execute: true,
                                          ) ==
                                          true &&
                                      mounted) {
                                    await _refresh();
                                  }
                                },
                        ),
                      ),
                    ],
                  ),
              ],
            );
          },
        ),
      );

  static num? _kpi(Map report, String section, String key) =>
      (report[section] as Map?)?[key] as num?;

  String _insight(Map<String, dynamic>? report) {
    if (report == null) return 'Les chiffres de la période sont indisponibles.';
    final margin = _kpi(report, 'gross_margin', 'net_goods_revenue_cdf');
    final previous = _kpi(
      (report['previous'] as Map?) ?? {},
      'gross_margin',
      'net_goods_revenue_cdf',
    );
    final net = _kpi(report, 'finance', 'net_profit_cdf');
    final change = ReportFormat.change(margin, previous);
    final trend = change == null || change == '0,00 %'
        ? null
        : 'Les ventes livrées évoluent de $change par rapport à la période précédente.';
    final detail = net == null
        ? 'Rapprochez les coûts de sortie pour connaître votre résultat net.'
        : net < 0
            ? 'Le résultat net est de ${ReportFormat.money(net, 'CDF')}. Vérifiez les charges et le coût des marchandises vendues.'
            : 'Le résultat net de la période atteint ${ReportFormat.money(net, 'CDF')}.';
    return [if (trend != null) trend, detail].join(' ');
  }

  Widget _insightCard() => FutureBuilder<Map<String, dynamic>>(
        future: _report,
        builder: (context, snapshot) => Card(
          child: ListTile(
            leading: const Icon(Icons.auto_awesome),
            title: const Text('Mariel'),
            subtitle: Text(
              _insight(snapshot.data),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.pushNamed(context, '/ai-assistant'),
          ),
        ),
      );

  List<Widget> _reportCards(Map<String, dynamic> report) {
    final sales = report['sales'] as Map? ?? {};
    final finance = report['finance'] as Map? ?? {};
    final previous = report['previous'] as Map? ?? {};
    final priorFinance = previous['finance'] as Map? ?? {};
    final operations = report['operations'] as Map? ?? {};
    final margin = report['gross_margin'] as Map?;
    final marginIncomplete = margin != null &&
        ((margin['missing_costs'] as num? ?? 0) > 0 ||
            (margin['missing_exchange_rates'] as num? ?? 0) > 0);
    final unvaluedStock = operations['stock_unvalued_positions'] as num? ?? 0;
    final daily = List<Map<String, dynamic>>.from(
      sales['daily'] as List? ?? [],
    );
    return [
      _metrics(
        'Sur la période sélectionnée',
        [
          ('Dépenses', finance['expenses_cdf'], Icons.receipt_long_outlined),
          ('Achats', finance['purchase_cost_cdf'], Icons.shopping_bag_outlined),
          if (finance.containsKey('supplier_rebates_received_cdf'))
            (
              'Ristournes encaissées',
              finance['supplier_rebates_received_cdf'],
              Icons.payments_outlined,
            ),
        ],
        previous: {
          'Dépenses': priorFinance['expenses_cdf'],
          'Achats': priorFinance['purchase_cost_cdf'],
          'Ristournes encaissées':
              priorFinance['supplier_rebates_received_cdf'],
        },
      ),
      const SizedBox(height: 16),
      if (margin != null) ...[
        if (marginIncomplete)
          const Padding(
            padding: EdgeInsets.only(top: AppTheme.spaceSmall),
            child: Text(
              'Marge indisponible : des coûts de sortie ou des taux de change d’origine manquent.',
            ),
          ),
        const SizedBox(height: AppTheme.spaceLarge),
      ],
      _metrics('Situation actuelle', [
        (
          'Valeur du stock',
          operations['stock_value_cdf'],
          Icons.inventory_2_outlined,
        ),
      ]),
      if (unvaluedStock > 0)
        const Padding(
          padding: EdgeInsets.only(top: AppTheme.spaceSmall),
          child: Text(
            'La valeur totale du stock est indisponible tant que certains coûts d’ouverture manquent.',
          ),
        ),
      const SizedBox(height: 16),
      _section(
        'Activité commerciale',
        daily.isEmpty
            ? const Text('Aucune commande sur cette période.')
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
              Icon(
                Icons.auto_awesome_outlined,
                color: colors.primary,
                size: 22,
              ),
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
                      colors.primary.withValues(alpha: 0.08),
                      colors.surface,
                    ),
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

  Widget _metrics(
    String title,
    List<(String, Object?, IconData)> entries, {
    Map<String, Object?> previous = const {},
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.titleSmall),
        const SizedBox(height: AppTheme.spaceMedium),
        ResponsiveCardGrid(
          maxColumns: 4,
          children: [
            for (final (label, amount, icon) in entries)
              _metricCard(label, amount as num?, icon, previous[label] as num?),
          ],
        ),
      ],
    );
  }

  Widget _metricCard(String label, num? amount, IconData icon, num? previous) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final net = label == 'Résultat net';
    final negative = amount != null && amount < 0;
    final tone = net && amount != null && amount != 0
        ? (negative ? const Color(0xffe3323f) : AppTheme.positive(context))
        : colors.onSurface;
    final change = ReportFormat.change(amount, previous);
    final changeColor = amount == previous
        ? colors.onSurfaceVariant
        : change?.startsWith('-') == true
            ? colors.error
            : AppTheme.positive(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              net && negative ? Icons.warning_amber_rounded : icon,
              color: tone,
              size: 20,
            ),
            const SizedBox(height: AppTheme.spaceMedium),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                ReportFormat.money(amount, 'CDF'),
                maxLines: 1,
                softWrap: false,
                style: theme.textTheme.titleLarge?.copyWith(
                  color: tone,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Text(label, style: theme.textTheme.bodySmall),
            if (change != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Tooltip(
                  message: 'Par rapport à la période précédente',
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: changeColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Text(
                        change,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: changeColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _salesChart(List<Map<String, dynamic>> daily) => ChartWidget(
        title: 'Commandes par jour (équivalent CDF)',
        data: [
          for (final row in daily)
            {'date': row['day'], 'amount': row['revenue_cdf']},
        ],
      );
}
