import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/report_format.dart';
import '../../models/report_period.dart';
import '../../routes/app_routes.dart';
import '../../services/financial_dashboard_service.dart';
import '../../services/role_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/custom_bottom_bar.dart';
import '../../widgets/responsive_card_grid.dart';
import '../../widgets/treasury_account_form.dart';
import '../reports_analytics/widgets/kpi_widget.dart';
import 'widgets/cash_flow_chart_widget.dart';
import 'widgets/cash_position_card_widget.dart';

class FinancialDashboard extends StatefulWidget {
  const FinancialDashboard({super.key, this.service});

  final FinancialDashboardService? service;

  @override
  State<FinancialDashboard> createState() => _FinancialDashboardState();
}

class _FinancialDashboardState extends State<FinancialDashboard> {
  late final _service = widget.service ?? FinancialDashboardService();
  late final _today = DateUtils.dateOnly(DateTime.now());
  late var _range =
      DateTimeRange(start: DateTime(_today.year, _today.month), end: _today);
  ReportPeriod get _period =>
      ReportPeriod.fromSelection('Personnalisé', _today, customRange: _range);
  String _currency = 'CDF';
  int _generation = 0;
  bool _loading = true;
  bool _exporting = false;
  bool _failed = false;
  Map<String, dynamic>? _data;
  Map<String, dynamic>? _previous;

  @override
  void initState() {
    super.initState();
    _refresh();
    _service.subscribe(() {
      if (mounted && !_loading) _refresh();
    });
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool clear = false}) async {
    final generation = ++_generation;
    final currency = _currency;
    final period = _period;
    setState(() {
      _loading = true;
      _failed = false;
      if (clear) _data = null;
    });
    try {
      final (current, previous) = await (
        _service.load(period, currency),
        _service
            .load(period.previous('Personnalisé'), currency,
                includePosition: false)
            .then<Map<String, dynamic>?>((rows) => rows,
                onError: (Object _) => null),
      ).wait;
      if (!mounted || generation != _generation) return;
      setState(() {
        _data = current;
        _previous = previous;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _pickRange() async {
    final dates = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: _today,
      initialDateRange: _range,
    );
    if (!mounted || dates == null) return;
    setState(() => _range = dates);
    await _refresh(clear: true);
  }

  List<Map<String, dynamic>> _rows(String key) =>
      List<Map<String, dynamic>>.from(_data?[key] as List? ?? []);
  String _money(num? value) => ReportFormat.money(value, _currency);

  Widget _kpi(String title, String key, IconData icon,
      {bool percentage = false, bool days = false, bool compare = true}) {
    final value = _data?[key] as num?;
    final noReceivables = _data?['receivables'] == 0;
    final prior = _previous?[key] as num?;
    final change =
        compare && value != prior ? ReportFormat.change(value, prior) : null;
    return KPIWidget(
      title: title,
      value: days && noReceivables && (value == null || value == 0)
          ? 'Aucune créance'
          : value == null
              ? (days
                  ? 'Aucune facture soldée'
                  : percentage
                      ? 'Données insuffisantes'
                      : 'Indisponible')
              : percentage
                  ? ReportFormat.percent(value)
                  : days
                      ? '${value.toStringAsFixed(1).replaceAll('.', ',')} j'
                      : _money(value),
      icon: icon,
      change: change,
      isPositive: change?.startsWith('+') ?? false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tableau financier'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _loading ? null : () => _refresh(),
            icon: const Icon(Icons.refresh),
          ),
          if (RoleService.instance.canManageUsers)
            PopupMenuButton<String>(
              tooltip: 'Options',
              onSelected: (route) => Navigator.pushNamed(context, route),
              itemBuilder: (_) => const [
                PopupMenuItem(
                    value: AppRoutes.securityAlertCenter,
                    child: Text('Alertes de sécurité')),
                PopupMenuItem(
                    value: AppRoutes.auditLog, child: Text('Journal d’audit')),
              ],
            ),
        ],
      ),
      bottomNavigationBar: const CustomBottomBar(currentIndex: -1),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _pickRange,
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: Text('${ReportFormat.date(_period.startDate)} – '
                        '${ReportFormat.date(_range.end.toIso8601String().split('T').first)}'),
                  ),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'CDF', label: Text('CDF')),
                      ButtonSegment(value: 'USD', label: Text('USD')),
                    ],
                    selected: {_currency},
                    onSelectionChanged: (values) {
                      if (values.single == _currency) return;
                      setState(() => _currency = values.single);
                      _refresh(clear: true);
                    },
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.loliexpressRed,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _newOperation,
                    icon: const Icon(Icons.add),
                    label: const Text('Nouvelle opération'),
                  ),
                ],
              ),
              if (_loading) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (_failed)
                ListTile(
                  leading: const Icon(Icons.warning_amber_outlined),
                  title: Text(_data == null
                      ? 'Données financières indisponibles.'
                      : 'Actualisation impossible. Dernières données affichées.'),
                  trailing: TextButton(
                      onPressed: () => _refresh(),
                      child: const Text('Réessayer')),
                ),
              const SizedBox(height: 12),
              if (_data != null) ...[
                CashPositionCardWidget(
                    accounts: _rows('accounts'), onTap: _showAccounts),
                const SizedBox(height: 12),
                CashFlowChartWidget(
                    data: _rows('flow'), period: _period, currency: _currency),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: Text('Indicateurs · $_currency',
                          style: theme.textTheme.titleLarge),
                    ),
                    IconButton(
                      tooltip: 'Définitions des indicateurs',
                      onPressed: _showIndicatorDefinitions,
                      icon: const Icon(Icons.info_outline),
                    ),
                  ],
                ),
                const Text('Comparaison avec la période précédente.'),
                const SizedBox(height: 8),
                ResponsiveCardGrid(children: [
                  _kpi('Revenus nets livrés', 'totalRevenue',
                      Icons.receipt_long_outlined),
                  _kpi('Créances ouvertes actuelles', 'receivables',
                      Icons.schedule_outlined,
                      compare: false),
                  _kpi('Charges réglées', 'totalExpenses',
                      Icons.payments_outlined),
                  _kpi('Achats hors annulations', 'purchases',
                      Icons.shopping_bag_outlined),
                  _kpi('Trésorerie nette de la période', 'netCashFlow',
                      Icons.swap_vert),
                  if (_currency == 'CDF')
                    _kpi('Marge de change au guichet', 'counterForexSpreadCdf',
                        Icons.currency_exchange),
                  _kpi('Marge brute', 'profitMargin', Icons.trending_up,
                      percentage: true),
                  _kpi('Marge nette', 'netMargin',
                      Icons.account_balance_wallet_outlined,
                      percentage: true),
                  _kpi('Délai moyen de paiement (DSO)', 'paymentDays',
                      Icons.timer_outlined,
                      days: true),
                  _kpi('Taux de recouvrement', 'recoveryRate',
                      Icons.check_circle_outline,
                      percentage: true),
                ]),
              ],
              const SizedBox(height: 20),
              Text('Outils comptables', style: theme.textTheme.titleLarge),
              Card(
                  child: Column(children: [
                _tool(Icons.account_balance_outlined, 'Rapprochement bancaire',
                    _data == null ? null : _reconcileBank),
                const Divider(height: 1),
                _tool(
                    Icons.file_download_outlined,
                    _exporting ? 'Export en cours…' : 'Export comptable · CSV',
                    _exporting ? null : _exportJournal),
                const Divider(height: 1),
                _tool(Icons.history_outlined, 'Journal des opérations',
                    _showJournal),
                const Divider(height: 1),
                _tool(
                    Icons.assessment_outlined,
                    'Rapports financiers',
                    () => Navigator.pushNamed(
                        context, AppRoutes.reportsAnalytics)),
              ])),
              if (_data != null) ...[
                const SizedBox(height: 20),
                Text('Créances par facture', style: theme.textTheme.titleLarge),
                if (_rows('openInvoices').isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text('Aucune créance ouverte dans cette devise.'),
                  ),
                for (final row in _rows('openInvoices')) _invoiceTile(row),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _tool(IconData icon, String title, VoidCallback? action) => ListTile(
        leading: Icon(icon),
        title: Text(title),
        trailing: const Icon(Icons.chevron_right),
        onTap: action,
      );

  Future<void> _newOperation() async {
    final route = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _tool(Icons.receipt_outlined, 'Enregistrer une dépense',
                  () => Navigator.pop(sheet, AppRoutes.expenses)),
              _tool(Icons.payments_outlined, 'Facturation et encaissement',
                  () => Navigator.pop(sheet, AppRoutes.invoiceGeneration)),
            ],
          )),
    );
    if (!mounted || route == null) return;
    await Navigator.pushNamed(context, route);
    if (mounted) await _refresh();
  }

  void _showIndicatorDefinitions() => showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Définitions des indicateurs'),
          scrollable: true,
          content: Text(
            'Achats et charges réglées sont présentés séparément.\n\n'
            'Marge nette\n'
            '(Revenu net − coût des marchandises vendues − charges réglées) ÷ revenu net.\n\n'
            'Recouvrement et DSO\n'
            'Sur les factures émises dans la période, le recouvrement rapporte les '
            'encaissements aux montants après avoirs. Le DSO mesure le délai moyen '
            'des factures intégralement réglées à la clôture.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Fermer'),
            ),
          ],
        ),
      );

  Widget _invoiceTile(Map<String, dynamic> row) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final overdue = (row['daysOverdue'] as num? ?? 0) > 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                    '${row['invoiceNumber']} · ${row['customerName'] ?? 'Client'}',
                    style: theme.textTheme.titleSmall),
                if (overdue)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Text('En retard',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          )),
                    ),
                  ),
              ],
            ),
            Text(
                '${_money(row['amount'] as num?)} · Échéance ${ReportFormat.date(row['dueDate'])}',
                style: theme.textTheme.bodySmall),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (overdue)
                  TextButton.icon(
                    onPressed: () => _remind(row),
                    icon: const Icon(Icons.mail_outline, size: 18),
                    label: const Text('Relancer le client'),
                  ),
                PopupMenuButton<String>(
                  tooltip: 'Actions de la facture',
                  onSelected: (action) async {
                    if (action == 'payment') {
                      await Navigator.pushNamed(
                          context, AppRoutes.invoiceGeneration,
                          arguments: row['id']);
                      if (mounted) await _refresh();
                    } else {
                      await _remind(row);
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                        value: 'payment', child: Text('Encaisser la facture')),
                    if (!overdue)
                      const PopupMenuItem(
                          value: 'remind', child: Text('Relancer le client')),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _remind(Map<String, dynamic> row) async {
    final email = (row['customerEmail'] as String?)?.trim();
    if (email != null && email.isNotEmpty) {
      try {
        if (await launchUrl(Uri(
          scheme: 'mailto',
          path: email,
          query:
              'subject=${Uri.encodeComponent("Rappel de paiement · ${row['invoiceNumber']}")}'
              '&body=${Uri.encodeComponent("Bonjour, le solde de votre facture est de ${_money(row['amount'] as num?)}.")}',
        ))) {
          return;
        }
      } catch (_) {
        // The device may not have a mail application.
      }
    }
    _feedback(email == null || email.isEmpty
        ? 'Ce client ne dispose pas d’adresse e-mail.'
        : 'La messagerie est indisponible.');
  }

  void _showAccounts() {
    final accounts = _rows('accounts');
    showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: const Text('Comptes de trésorerie'),
              scrollable: true,
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                if (accounts.isEmpty) const Text('Aucun compte actif.'),
                for (final row in accounts)
                  ListTile(
                    title: Text(row['name'] as String),
                    subtitle: Text(_channel(row['channel'])),
                    trailing: Text(ReportFormat.money(
                        row['balance'] as num?, row['currency'] as String)),
                  ),
              ]),
              actions: [
                TextButton(
                    onPressed: () {
                      Navigator.pop(dialog);
                      _showCashReconciliation();
                    },
                    child: const Text('Rapprocher les caisses')),
                if (RoleService.instance
                    .hasPermission('treasury.accounts.open'))
                  TextButton(
                      onPressed: () async {
                        Navigator.pop(dialog);
                        if (await showTreasuryAccountForm(context) && mounted) {
                          await _refresh();
                        }
                      },
                      child: const Text('Ouvrir un compte')),
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Fermer')),
              ],
            ));
  }

  void _showCashReconciliation() {
    final data = _service.getCashReconciliation();
    showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: const Text('Rapprochement des caisses'),
              scrollable: true,
              content: FutureBuilder(
                future: data,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return const Text('Rapprochement indisponible.');
                  }
                  final rows = snapshot.data;
                  if (rows == null) return const LinearProgressIndicator();
                  if (rows.isEmpty) {
                    return const Text(
                        'Aucune caisse active dans votre périmètre.');
                  }
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final row in rows)
                      ListTile(
                        title: Text(row['name'].toString()),
                        subtitle: Text(
                            'Écart · ${ReportFormat.money(row['difference'] as num?, row['currency'] as String)}'),
                      ),
                  ]);
                },
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Fermer'))
              ],
            ));
  }

  void _reconcileBank() {
    final accounts = _rows('accounts')
        .where((row) => row['channel'] == 'bank_transfer')
        .toList();
    Map<String, dynamic>? selected = accounts.firstOrNull;
    num? statement;
    showDialog<void>(
        context: context,
        builder: (dialog) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                scrollable: true,
                title: const Text('Rapprochement bancaire'),
                content: selected == null
                    ? const Text(
                        'Aucun compte bancaire actif dans votre périmètre.')
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        DropdownButtonFormField<String>(
                          initialValue: selected!['id'] as String,
                          isExpanded: true,
                          decoration: const InputDecoration(
                              labelText: 'Compte bancaire'),
                          items: [
                            for (final account in accounts)
                              DropdownMenuItem(
                                  value: account['id'] as String,
                                  child: Text(
                                      '${account['name']} · ${account['currency']}',
                                      overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (value) => update(() {
                            selected = accounts
                                .firstWhere((row) => row['id'] == value);
                            statement = null;
                          }),
                        ),
                        const SizedBox(height: 12),
                        Text(
                            'Solde ERP · ${ReportFormat.money(selected!['balance'] as num?, selected!['currency'] as String)}'),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: ValueKey(selected!['id']),
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true, signed: true),
                          decoration: const InputDecoration(
                              labelText: 'Solde du relevé bancaire'),
                          onChanged: (value) => update(() {
                            final amount = num.tryParse(value
                                .replaceAll(RegExp(r'\s'), '')
                                .replaceAll(',', '.'));
                            statement = amount != null && amount.isFinite
                                ? amount
                                : null;
                          }),
                        ),
                        if (statement != null) ...[
                          const SizedBox(height: 12),
                          Text(
                              'Écart (relevé − ERP) · ${ReportFormat.money(statement! - (selected!['balance'] as num), selected!['currency'] as String)}'),
                        ],
                      ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('Fermer'))
                ],
              ),
            ));
  }

  static String _channel(Object? value) => switch (value) {
        'cash' => 'Caisse',
        'mobile_money' => 'Mobile Money',
        _ => 'Banque',
      };

  String _journalDate(Object? value) {
    final date = DateTime.tryParse(value?.toString() ?? '');
    if (date == null) return 'Date indisponible';
    final local = date.toUtc().add(const Duration(hours: 1));
    return '${ReportFormat.date(value)} à ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  void _showJournal() {
    final period = _period;
    final currency = _currency;
    final data = _service.journal(period, currency, 0);
    showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
              scrollable: true,
              title: Text('Journal des opérations · $currency'),
              content: SizedBox(
                  width: 460,
                  child: FutureBuilder(
                    future: data,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return const Text('Le journal est indisponible.');
                      }
                      final rows = snapshot.data;
                      if (rows == null) return const LinearProgressIndicator();
                      if (rows.isEmpty) {
                        return const Text(
                            'Aucune écriture dans cette devise sur la période.');
                      }
                      return Column(mainAxisSize: MainAxisSize.min, children: [
                        for (final row in rows.take(30))
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                                '${row['account']} · ${ReportFormat.money(row['signed_amount'] as num?, currency)}'),
                            subtitle: Text(
                                '${_journalDate(row['occurred_at'])} · ${_channel(row['channel'])}'
                                '${row['description'] == null ? '' : ' · ${row['description']}'}'
                                '${row['reference'] == null ? '' : '\n${row['reference']}'}'),
                          ),
                        if (rows.length > 30)
                          const Text(
                              'Les 30 dernières écritures sont affichées. Le CSV comprend toute la période.'),
                      ]);
                    },
                  )),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Fermer')),
              ],
            ));
  }

  Future<void> _exportJournal() async {
    final period = _period;
    final currency = _currency;
    setState(() => _exporting = true);
    String cell(Object? value) {
      var text = value?.toString() ?? '';
      if (value is String && RegExp(r'^\s*[=+@-]').hasMatch(text)) {
        text = "'$text";
      }
      if (value is num) text = text.replaceAll('.', ',');
      return '"${text.replaceAll('"', '""')}"';
    }

    try {
      final csv = StringBuffer(
          '\uFEFFDate;Compte;Canal;Référence;Libellé;Devise;Entrée;Sortie\r\n');
      for (var offset = 0;; offset += 500) {
        final rows = await _service.journal(period, currency, offset);
        for (final row in rows) {
          final amount = row['signed_amount'] as num;
          final values = [
            _journalDate(row['occurred_at']),
            row['account'],
            _channel(row['channel']),
            row['reference'],
            row['description'],
            currency,
            if (amount > 0) amount else null,
            if (amount < 0) -amount else null,
          ];
          csv.write('${values.map(cell).join(';')}\r\n');
        }
        if (rows.length < 500) break;
      }
      if (!mounted) return;
      final name = 'journal_comptable_${currency}_${period.startDate}.csv';
      await SharePlus.instance.share(ShareParams(
        files: [
          XFile.fromData(utf8.encode(csv.toString()), mimeType: 'text/csv')
        ],
        fileNameOverrides: [name],
      ));
    } catch (_) {
      _feedback('L’export du journal a échoué. Réessayez.');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _feedback(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }
}
