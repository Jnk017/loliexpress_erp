import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../models/report_format.dart';
import 'chart_widget.dart';
import 'kpi_widget.dart';

typedef _Row = Map<String, dynamic>;
typedef _Detail = ({String title, String detail, String value, _Row? contact});

class DecisionReport {
  DecisionReport(this.data, this.currency);

  final Map<String, dynamic> data;
  final String currency;

  List<_Row> _rows(String key) => (data[key] as List).cast<_Row>();
  String _money(num? value) => ReportFormat.money(value, currency);
  String _number(num value) => NumberFormat.decimalPattern('fr').format(value);
  num _sum(Iterable<_Row> rows, [String key = 'amount']) =>
      rows.fold<int>(
          0, (total, row) => total + ((row[key] as num) * 100).round()) /
      100;

  Map<String, List<_Row>> _group(List<_Row> rows, String Function(_Row) label) {
    final result = <String, List<_Row>>{};
    for (final row in rows) {
      (result[label(row)] ??= []).add(row);
    }
    return result;
  }

  List<MapEntry<String, List<_Row>>> _rank(Map<String, List<_Row>> groups) =>
      groups.entries.toList()
        ..sort((a, b) {
          final amount = _sum(b.value).compareTo(_sum(a.value));
          return amount == 0 ? a.key.compareTo(b.key) : amount;
        });

  _Detail _transaction(_Row row) => (
        title: row['reference']?.toString() ?? 'Opération',
        detail: ReportFormat.date(row['date']),
        value: _money(row['amount'] as num),
        contact: null
      );

  Widget _kpi(String title, String value, IconData icon) =>
      KPIWidget(title: title, value: value, icon: icon, isPositive: true);

  Widget _panel(String title, String subtitle, List<Widget> children) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Builder(
                  builder: (context) => Text(title,
                      style: Theme.of(context).textTheme.titleMedium)),
              Text(subtitle),
              const SizedBox(height: 12),
              ...children,
            ],
          ),
        ),
      );

  Widget _groups(
    BuildContext context,
    String title,
    Map<String, List<_Row>> groups, {
    required num Function(List<_Row>) measure,
    required _Detail Function(_Row) detail,
    bool monetary = true,
    Widget Function(String, List<_Row>)? breakdown,
  }) {
    final ranked = groups.entries.where((e) => measure(e.value) > 0).toList()
      ..sort((a, b) {
        final amount = measure(b.value).compareTo(measure(a.value));
        return amount == 0 ? a.key.compareTo(b.key) : amount;
      });
    var grouped = Map<String, List<_Row>>.fromEntries(
      ranked.take(ranked.length > 6 ? 5 : 6),
    );
    if (ranked.length > 6) {
      var other = 'Autres';
      while (grouped.containsKey(other)) {
        other = '$other groupes';
      }
      grouped[other] = [for (final entry in ranked.skip(5)) ...entry.value];
    }
    return ChartWidget(
      title: title,
      currency: monetary ? currency : null,
      data: [
        for (final entry in grouped.entries)
          {'label': entry.key, 'amount': measure(entry.value)},
      ],
      onDrillDown: (label) {
        final rows = grouped[label] ?? const [];
        _open(context, label, rows.map(detail).toList(),
            summary: breakdown?.call(label, rows));
      },
    );
  }

  Widget _openButton(BuildContext context, String title, List<_Detail> rows,
          {Widget? summary}) =>
      OutlinedButton.icon(
        icon: const Icon(Icons.list_alt_outlined),
        label: Text(title),
        onPressed: () => _open(context, title, rows, summary: summary),
      );

  void _open(BuildContext context, String title, List<_Detail> rows,
      {Widget? summary}) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 640),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Row(children: [
                  Expanded(
                      child: Text(title,
                          style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(
                    tooltip: 'Fermer',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ]),
                Expanded(
                  child: ListView.builder(
                    itemCount: rows.length + 1,
                    itemBuilder: (context, index) => index == 0
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                                if (summary != null) summary,
                                if (rows.isEmpty) _empty(),
                              ])
                        : _detailTile(context, rows[index - 1]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _detailTile(BuildContext context, _Detail row) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(row.title),
            subtitle: Text(row.detail),
            trailing: Text(row.value),
          ),
          if (row.contact case final contact?)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                icon: const Icon(Icons.mark_email_unread_outlined),
                label: const Text('Relancer le client'),
                onPressed: () => _remind(context, contact, row.value),
              ),
            ),
          const Divider(height: 1),
        ],
      );

  Future<void> _remind(
      BuildContext context, _Row contact, String amount) async {
    final email = contact['email']?.toString().trim() ?? '';
    final phone =
        contact['phone']?.toString().replaceAll(RegExp(r'[^+0-9]'), '') ?? '';
    final subject = 'Rappel de règlement · ${contact['reference']}';
    final message = 'Bonjour, le solde de votre facture '
        '${contact['reference']} est de $amount. '
        'Merci de nous tenir informés de la date prévue du règlement.';
    final uri = email.contains('@')
        ? Uri(
            scheme: 'mailto',
            path: email,
            query:
                'subject=${Uri.encodeComponent(subject)}&body=${Uri.encodeComponent(message)}')
        : phone.length >= 8
            ? Uri(
                scheme: 'sms',
                path: phone,
                query: 'body=${Uri.encodeComponent(message)}')
            : null;
    if (uri != null) {
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
      } catch (_) {
        // Keep the report open when the device has no messaging handler.
      }
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(uri == null
            ? 'Ce client ne dispose pas de coordonnées utilisables.'
            : 'Aucune application de messagerie disponible.'),
      ));
    }
  }

  Widget _empty([String message = 'Aucune donnée pour cette période.']) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Column(children: [
          const Icon(Icons.insights_outlined, size: 30),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center),
        ]),
      );

  List<Widget> sales(BuildContext context) {
    final orders = _rows('orders');
    final lines = _rows('lines');
    final history = _rows('history');
    final categories = _group(lines, (r) => r['category'].toString());
    final representatives =
        _rank(_group(orders, (r) => r['representative'].toString()));
    final months = _group(history, (r) => r['month'].toString());
    return [
      _kpi('Total des commandes hors annulations', _money(_sum(orders)),
          Icons.receipt_long_outlined),
      _groups(context, 'Commandes par jour',
          _group(orders, (r) => ReportFormat.date(r['date'])),
          measure: _sum, detail: _transaction),
      _groups(context, 'Ventes par catégorie · lignes HT', categories,
          measure: _sum,
          detail: (row) => (
                title: row['product']?.toString() ?? 'Produit retiré',
                detail:
                    '${row['reference']} · ${ReportFormat.date(row['date'])}',
                value: _money(row['amount'] as num),
                contact: null
              ),
          breakdown: (_, rows) => _panel('Top 5 des produits',
                  'Part du montant HT des lignes de cette sélection.', [
                for (final entry in _rank(_group(rows,
                        (r) => r['product']?.toString() ?? 'Produit retiré'))
                    .take(5))
                  _shareRow(entry.key, _sum(entry.value), _sum(rows)),
              ])),
      _panel('Classement des représentants',
          'Commandes hors annulations, montant et panier moyen.', [
        if (representatives.isEmpty) _empty(),
        for (final entry in representatives.take(5))
          ListTile(
            title: Text(entry.key),
            subtitle: Text(
                '${entry.value.length} commandes · Moyenne ${_money(_sum(entry.value) / entry.value.length)}'),
            trailing: Text(_money(_sum(entry.value))),
            onTap: () => _open(
                context, entry.key, entry.value.map(_transaction).toList()),
          ),
        if (representatives.length > 5)
          _openButton(context, 'Classement complet', [
            for (final entry in representatives)
              (
                title: entry.key,
                detail:
                    '${entry.value.length} commandes · Moyenne ${_money(_sum(entry.value) / entry.value.length)}',
                value: _money(_sum(entry.value)),
                contact: null
              ),
          ]),
      ]),
      _panel('Prévisions de ventes',
          'Moyenne des mois complets documentés parmi les trois derniers.', [
        if (months.length < 2)
          _empty(
              'Historique insuffisant. Deux mois complets avec des commandes sont nécessaires.')
        else
          _kpi('Projection pour un mois', _money(_sum(history) / months.length),
              Icons.trending_up_outlined),
        if (history.isNotEmpty)
          _groups(context, 'Historique utilisé', months,
              measure: _sum, detail: _transaction),
      ]),
    ];
  }

  Widget _shareRow(String label, num amount, num total) {
    final fraction = total > 0 ? (amount / total).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(label),
        Text('${_money(amount)} · ${ReportFormat.percent(fraction * 100)}'),
        LinearProgressIndicator(value: fraction),
      ]),
    );
  }

  List<Widget> clients(BuildContext context) {
    final orders =
        _rows('orders').where((r) => r['customer_id'] != null).toList();
    final customers = _rank(_group(orders, (r) => r['customer_id'].toString()));
    final repeat = customers.where((entry) => entry.value.length >= 2).toList();
    final lifetime = _rows('lifetime');
    final average = customers.isEmpty ? null : _sum(orders) / customers.length;
    final groups = <String, List<_Row>>{};
    for (final entry in customers) {
      final rows = entry.value;
      final contribution = _sum(rows);
      final label =
          contribution > 0 && average != null && contribution >= average * 2
              ? 'VIP'
              : rows.length >= 2
                  ? 'Réguliers'
                  : 'Occasionnels';
      (groups[label] ??= []).addAll(rows);
    }
    return [
      _kpi('Clients rattachés au périmètre', _number(data['customers'] as num),
          Icons.people_outline),
      _groups(context, 'Segmentation · nombre de clients', groups,
          monetary: false,
          measure: (rows) =>
              _group(rows, (r) => r['customer_id'].toString()).length,
          detail: (row) => (
                title: '${row['customer']} · ${row['reference']}',
                detail: ReportFormat.date(row['date']),
                value: _money(row['amount'] as num),
                contact: null
              )),
      const Text(
          'VIP dès deux fois le CA moyen par client actif sur la période. Réguliers dès deux commandes.'),
      _panel(
          'Valeur client et rétention', 'Périmètre et devise sélectionnés.', [
        if (lifetime.isEmpty)
          _empty('Aucun historique client pour calculer la valeur vie.')
        else
          _kpi(
              'Valeur vie moyenne observée',
              _money(_sum(lifetime) / lifetime.length),
              Icons.timeline_outlined),
        if (orders.isNotEmpty)
          _kpi('Panier moyen', _money(_sum(orders) / orders.length),
              Icons.shopping_cart_outlined),
        if (customers.isNotEmpty)
          _kpi(
              'Taux de réachat',
              ReportFormat.percent(100 * repeat.length / customers.length),
              Icons.repeat_outlined),
        Text(
            '${repeat.length} clients ont commandé au moins deux fois dans la période.'),
        if (repeat.isNotEmpty)
          _openButton(context, 'Voir les clients récurrents', [
            for (final entry in repeat)
              (
                title: entry.value.first['customer'].toString(),
                detail: '${entry.value.length} commandes',
                value: _money(_sum(entry.value)),
                contact: null
              ),
          ]),
      ]),
    ];
  }

  List<Widget> expenses(BuildContext context) {
    final expenses = _rows('expenses');
    return [
      _groups(context, 'Dépenses payées par catégorie',
          _group(expenses, (r) => r['category'].toString()),
          measure: _sum, detail: _transaction),
      _groups(context, 'Dépenses payées par entrepôt',
          _group(expenses, (r) => r['warehouse'].toString()),
          measure: _sum, detail: _transaction),
    ];
  }

  String _leadTime(num days) {
    final minutes = (days * 1440).round();
    if (minutes < 60) return '$minutes min';
    if (minutes < 1440) return '${minutes ~/ 60} h ${minutes % 60} min';
    return '${days.toStringAsFixed(1).replaceAll('.', ',')} j';
  }

  List<Widget> purchases(BuildContext context) {
    final purchases = _rows('purchases');
    final received = purchases.where((r) => r['lead_days'] is num);
    final suppliers = _group(purchases, (r) => r['supplier'].toString());
    final total = _sum(purchases);
    return [
      _kpi('Montant des achats', _money(total), Icons.shopping_bag_outlined),
      _panel(
          'Délai de réapprovisionnement',
          'Entre la date d’achat et la première réception enregistrée avant la fin de période.',
          [
            if (received.isEmpty)
              _empty(
                  'Aucune réception rapprochée pour les achats de cette période.')
            else ...[
              _kpi(
                  'Délai moyen · ${received.length}/${purchases.length} achats',
                  _leadTime(received.fold<num>(
                          0, (sum, r) => sum + (r['lead_days'] as num)) /
                      received.length),
                  Icons.schedule_outlined),
              _openButton(context, 'Voir les achats rapprochés', [
                for (final row in received)
                  (
                    title: '${row['reference']} · ${row['supplier']}',
                    detail: ReportFormat.date(row['date']),
                    value: _leadTime(row['lead_days'] as num),
                    contact: null
                  ),
              ]),
            ],
          ]),
      _groups(context, 'Achats par fournisseur', suppliers,
          measure: _sum, detail: _transaction),
      _panel('Top 5 fournisseurs',
          'Part du montant total des achats dans la devise sélectionnée.', [
        if (suppliers.isEmpty) _empty(),
        for (final entry in _rank(suppliers).take(5))
          InkWell(
            onTap: () => _open(
                context, entry.key, entry.value.map(_transaction).toList()),
            child: _shareRow(entry.key, _sum(entry.value), total),
          ),
      ]),
    ];
  }

  String _bucket(_Row row) {
    final due = DateTime.tryParse(row['due_date']?.toString() ?? '');
    if (due == null) return 'Échéance non renseignée';
    final now = DateTime.now().toUtc().add(const Duration(hours: 1));
    final local = due.toUtc().add(const Duration(hours: 1));
    final days = DateTime.utc(now.year, now.month, now.day)
        .difference(DateTime.utc(local.year, local.month, local.day))
        .inDays;
    return days <= 0
        ? 'Non échu'
        : days <= 30
            ? '1–30 jours'
            : days <= 60
                ? '31–60 jours'
                : days <= 90
                    ? '61–90 jours'
                    : 'Plus de 90 jours';
  }

  _Detail _invoice(_Row row) {
    final bucket = _bucket(row);
    final overdue = bucket != 'Non échu' && bucket != 'Échéance non renseignée';
    return (
      title: '${row['customer']} · ${row['reference']}',
      detail: 'Échéance du ${ReportFormat.date(row['due_date'])} · $bucket',
      value: _money(row['outstanding_amount'] as num),
      contact: overdue ? row : null
    );
  }

  List<Widget> aging(BuildContext context) {
    final invoices = _rows('receivables');
    final groups = _group(invoices, _bucket);
    return [
      _kpi('Total à recevoir', _money(_sum(invoices, 'outstanding_amount')),
          Icons.receipt_long_outlined),
      const Text('Solde actuel des factures, après paiements et avoirs.'),
      _groups(context, 'Vieillissement des créances', groups,
          measure: (rows) => _sum(rows, 'outstanding_amount'),
          detail: _invoice),
      _panel('Tranches d’ancienneté',
          'Jours de retard à la date de consultation.', [
        for (final bucket in [
          'Non échu',
          '1–30 jours',
          '31–60 jours',
          '61–90 jours',
          'Plus de 90 jours',
          if (groups.containsKey('Échéance non renseignée'))
            'Échéance non renseignée'
        ])
          ListTile(
            title: Text(bucket),
            trailing: Text(
                _money(_sum(groups[bucket] ?? const [], 'outstanding_amount'))),
            onTap: groups[bucket] == null
                ? null
                : () => _open(
                    context, bucket, groups[bucket]!.map(_invoice).toList()),
          ),
      ]),
      _panel(
          'Factures ouvertes',
          invoices.length == 1
              ? '1 facture dans cette devise.'
              : '${invoices.length} factures dans cette devise.',
          [
            if (invoices.isEmpty)
              _empty('Aucune créance ouverte dans cette devise.'),
            for (final row in invoices.take(4))
              _detailTile(context, _invoice(row)),
            if (invoices.length > 4)
              _openButton(context, 'Voir toutes les factures',
                  invoices.map(_invoice).toList()),
          ]),
    ];
  }

  List<Widget> inventory(BuildContext context) {
    final stock = _rows('stock');
    final activity = _rows('activity');
    final rotation = _rows('rotation');
    final warehouses = _group(stock, (r) => r['warehouse'].toString());
    final unvalued = stock.where((r) => r['value_cdf'] == null).length;
    String status(_Row row) => (row['quantity'] as num) <= 0
        ? 'Rupture'
        : row['reorder_level'] is num &&
                (row['quantity'] as num) <= (row['reorder_level'] as num)
            ? 'Stock faible'
            : 'En stock';
    _Detail level(_Row row) => (
          title: row['product'].toString(),
          detail:
              '${row['warehouse']} · ${status(row)}${row['reorder_level'] == null ? '' : ' · Seuil ${row['reorder_level']}'}',
          value: '${row['quantity']}',
          contact: null
        );
    final alerts = stock.where((r) => status(r) != 'En stock').toList();
    return [
      _panel('Évaluation du stock',
          'Stock actuel valorisé au CMP en CDF, devise de tenue du stock.', [
        if (stock.isEmpty)
          _empty('Aucune référence en stock sur ce périmètre.')
        else if (unvalued != 0)
          Text(
              'Valeur indisponible · $unvalued positions ont un coût d’ouverture ou un CMP manquant.')
        else
          _kpi(
              'Valeur totale',
              ReportFormat.money(_sum(stock, 'value_cdf'), 'CDF'),
              Icons.account_balance_wallet_outlined),
        if (stock.isNotEmpty)
          _openButton(context, 'Voir les positions valorisées', [
            for (final row in stock)
              (
                title: row['product'].toString(),
                detail:
                    '${row['warehouse']} · ${row['quantity']} unités de base',
                value: ReportFormat.money(row['value_cdf'] as num?, 'CDF'),
                contact: null
              ),
          ]),
      ]),
      _groups(
          context, 'État des références par entrepôt', _group(stock, status),
          measure: (rows) => rows.length, monetary: false, detail: level),
      _panel('Ruptures et stocks faibles',
          'Niveaux par produit et par entrepôt.', [
        if (alerts.isEmpty)
          _empty('Aucune rupture ou alerte de seuil enregistrée.'),
        for (final row in alerts.take(5)) _detailTile(context, level(row)),
        if (alerts.length > 5)
          _openButton(
              context, 'Voir toutes les alertes', alerts.map(level).toList()),
      ]),
      _panel(
          'Rotation et performance des entrepôts',
          'Rotation = sorties valorisées des ventes ÷ valeur moyenne du stock. Disponibilité = part des références en stock.',
          [
            if (warehouses.isEmpty) _empty(),
            for (final entry in warehouses.entries)
              ListTile(
                title: Text(entry.key),
                subtitle: Text(
                    'Disponibilité ${ReportFormat.percent(100 * entry.value.where((r) => status(r) != 'Rupture').length / entry.value.length)}'),
                trailing: Text(switch (rotation
                    .where((r) => r['warehouse'] == entry.key)
                    .firstOrNull?['turns']) {
                  final num turns => '${_number(turns)} tours',
                  _ => 'Historique insuffisant',
                }),
                onTap: () =>
                    _open(context, entry.key, entry.value.map(level).toList()),
              ),
          ]),
      _groups(context, 'Mouvements par entrepôt',
          _group(activity, (r) => r['warehouse'].toString()),
          measure: (rows) => rows.length,
          monetary: false,
          detail: (row) => (
                title: row['product'].toString(),
                detail:
                    '${row['reference']} · ${ReportFormat.date(row['date'])}',
                value: '${row['quantity']}',
                contact: null
              )),
    ];
  }
}
