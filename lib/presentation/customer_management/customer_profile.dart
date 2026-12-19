import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/customer_service.dart';
import '../../services/role_service.dart';
import 'customer_form.dart';
import 'widgets/customer_pricing.dart';

class CustomerProfile extends StatefulWidget {
  const CustomerProfile({super.key, required this.customerId});

  final String customerId;

  @override
  State<CustomerProfile> createState() => _CustomerProfileState();
}

class _CustomerProfileState extends State<CustomerProfile> {
  final _service = CustomerService.instance;
  late DateTimeRange _period;
  late Future<_ProfileData> _profile;

  @override
  void initState() {
    super.initState();
    final today = DateUtils.dateOnly(DateTime.now());
    _period = DateTimeRange(
      start: DateTime(today.year, today.month),
      end: today,
    );
    _profile = _load();
  }

  Future<_ProfileData> _load() async {
    final customer = await _service.getCustomerById(widget.customerId);
    if (customer == null) throw StateError('Client indisponible');
    final end = _period.end;
    final rows = await Future.wait([
      _service.getCustomerOrders(widget.customerId,
          start: _period.start,
          endExclusive: DateTime(end.year, end.month, end.day + 1)),
      _service.getCustomerOrders(widget.customerId),
      _service.getCustomerOpenBalances(widget.customerId),
    ]);
    return _ProfileData(customer, rows[0], rows[1], rows[2]);
  }

  void _refresh() => setState(() => _profile = _load());

  Future<void> _choosePeriod() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final period = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: today,
      initialDateRange: _period,
    );
    if (mounted && period != null && period != _period) {
      setState(() {
        _period = period;
        _profile = _load();
      });
    }
  }

  Future<void> _edit(Map<String, dynamic> customer) async {
    final saved = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => CustomerForm(customer: customer)),
    );
    if (mounted && saved != null) _refresh();
  }

  Future<void> _editAccountingContact(Map<String, dynamic> customer) async {
    final values = <String, String>{
      for (final key in ['contact_person', 'phone', 'email', 'address'])
        key: customer[key]?.toString() ?? '',
    };
    final save = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Modifier les coordonnées'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (key, label) in const [
            ('contact_person', 'Contact'),
            ('phone', 'Téléphone'),
            ('email', 'E-mail'),
            ('address', 'Adresse'),
          ])
            TextFormField(
              initialValue: values[key],
              decoration: InputDecoration(labelText: label),
              onChanged: (text) => values[key] = text,
            ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Enregistrer')),
        ],
      ),
    );
    if (save != true || !mounted) return;
    try {
      await Supabase.instance.client
          .rpc('update_customer_accounting_contact', params: {
        'p_id': widget.customerId,
        'p_contact': values['contact_person'],
        'p_phone': values['phone'],
        'p_email': values['email'],
        'p_address': values['address'],
      });
      if (mounted) _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Coordonnées indisponibles. Vérifiez les champs et réessayez.')));
      }
    }
  }

  Future<void> _contact(Uri destination) async {
    try {
      if (await launchUrl(destination, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // A device may not provide an application for this scheme.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Aucune application compatible disponible.')),
      );
    }
  }

  String _date(Object? value) {
    if (value == null) return 'Non renseignée';
    final date = DateTime.tryParse(value.toString())?.toLocal();
    return date == null
        ? 'Non renseignée'
        : date.toString().substring(0, 10).split('-').reversed.join('/');
  }

  String _money(num amount, Object? currency) =>
      '${NumberFormat.decimalPattern('fr').format(amount)} ${currency ?? 'Devise inconnue'}';

  String _totals(List<Map<String, dynamic>> rows, String field) {
    final totals = <Object?, int>{};
    for (final row in rows) {
      final currency = row['currency'];
      final cents = ((row[field] as num) * 100).round();
      totals.update(currency, (sum) => sum + cents, ifAbsent: () => cents);
    }
    return totals.entries.map((e) => _money(e.value / 100, e.key)).join(' · ');
  }

  Widget _section(String title, List<Widget> content) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...content,
            ],
          ),
        ),
      );

  Widget _orderTile(Map<String, dynamic> order, {bool pending = false}) {
    final status = switch (order['order_status']) {
      'pending' => 'À confirmer',
      'confirmed' => 'Confirmée',
      'processing' => 'En préparation',
      'shipped' => 'Expédiée',
      _ => 'Livrée',
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(order['order_number'] as String),
      subtitle: Text([
        'Commandée le ${_date(order['order_date'])}',
        if (pending) status,
        if (pending && order['delivery_date'] != null)
          'Livraison prévue le ${_date(order['delivery_date'])}',
        _money(order['total_amount'] as num, order['currency']),
      ].join('\n')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Fiche client')),
      body: SafeArea(
        child: FutureBuilder<_ProfileData>(
          future: _profile,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = snapshot.data;
            if (data == null) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Impossible de charger la fiche client.'),
                    TextButton(
                        onPressed: _refresh, child: const Text('Réessayer')),
                  ],
                ),
              );
            }
            final customer = data.customer;
            final phone = (customer['phone'] as String? ?? '')
                .replaceAll(RegExp(r'[\s().-]'), '');
            final hasPhone = RegExp(r'^\+?\d+$').hasMatch(phone) &&
                RegExp(r'[1-9]').hasMatch(phone);
            final email = (customer['email'] as String? ?? '').trim();
            return RefreshIndicator(
              onRefresh: () async {
                _refresh();
                await _profile.then<void>((_) {}, onError: (Object _) {});
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  if ([
                    'orders.discount',
                    'customers.assigned',
                    'customers.full',
                    'customers.manage'
                  ].any(RoleService.instance.hasPermission))
                    CustomerPricing(customerId: widget.customerId),
                  _section(customer['company_name'] as String, [
                    Text(customer['is_active'] == false
                        ? 'Client inactif'
                        : 'Client actif'),
                    for (final field in const {
                      'contact_person': 'Contact',
                      'phone': 'Téléphone',
                      'email': 'E-mail',
                      'address': 'Adresse',
                      'city': 'Ville',
                      'commune': 'Commune',
                      'quartier': 'Quartier',
                      'postal_code': 'Code postal',
                    }.entries)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                            '${field.value} · ${_contactValue(customer[field.key], phone: field.key == 'phone')}'),
                      ),
                    const SizedBox(height: 6),
                    Text('Client depuis le ${_date(customer['created_at'])}'),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (hasPhone)
                          TextButton.icon(
                            onPressed: () =>
                                _contact(Uri(scheme: 'tel', path: phone)),
                            icon: const Icon(Icons.call_outlined),
                            label: const Text('Appeler'),
                          ),
                        if (email.isNotEmpty)
                          TextButton.icon(
                            onPressed: () =>
                                _contact(Uri(scheme: 'mailto', path: email)),
                            icon: const Icon(Icons.mail_outline),
                            label: const Text('Écrire'),
                          ),
                      ],
                    ),
                    if (RoleService.instance
                            .hasPermission('customers.contact.edit') &&
                        !RoleService.instance.hasPermission('customers.full'))
                      OutlinedButton.icon(
                        onPressed: () => _editAccountingContact(customer),
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('Modifier les coordonnées'),
                      ),
                    if (RoleService.instance.canViewAllOrders ||
                        RoleService.instance
                            .hasPermission('customers.manage') ||
                        RoleService.instance
                            .hasPermission('customers.assigned'))
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OutlinedButton.icon(
                          onPressed: () => _edit(customer),
                          icon: const Icon(Icons.edit_outlined),
                          label: const Text('Modifier les informations'),
                        ),
                      ),
                  ]),
                  _section('Ce que le client doit', [
                    if (data.balances.isEmpty)
                      const Text('Aucune facture à régler.'),
                    if (data.balances.isNotEmpty)
                      Text(
                          'Reste à encaisser · ${_totals(data.balances, 'outstanding_amount')}'),
                    for (final invoice in data.balances) _invoiceTile(invoice),
                  ]),
                  _section('Commandes en attente de livraison', [
                    if (data.pending.isEmpty)
                      const Text('Aucune commande en attente.'),
                    for (final order in data.pending)
                      _orderTile(order, pending: true),
                  ]),
                  _section('Achats sur la période', [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        onPressed: _choosePeriod,
                        icon: const Icon(Icons.date_range_outlined),
                        label: Text(
                            '${_date(_period.start)} – ${_date(_period.end)}'),
                      ),
                    ),
                    const Text(
                        'Commandes livrées, filtrées par date de commande.'),
                    if (data.purchases.isEmpty)
                      const Text('Aucun achat sur cette période.'),
                    if (data.purchases.isNotEmpty)
                      Text(
                          '${data.purchases.length} commande(s) · ${_totals(data.purchases, 'total_amount')}'),
                    for (final order in data.purchases) _orderTile(order),
                  ]),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _invoiceTile(Map<String, dynamic> invoice) {
    final due =
        DateTime.tryParse(invoice['due_date']?.toString() ?? '')?.toLocal();
    final overdue = due != null &&
        DateUtils.dateOnly(due).isBefore(DateUtils.dateOnly(DateTime.now()));
    final number = invoice['invoice_number'] as String?;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(number == null ? 'Facture' : 'Facture $number'),
      subtitle: Text(
        '${_money(invoice['outstanding_amount'] as num, invoice['currency'])} · '
        '${overdue ? 'En retard depuis le' : 'Échéance'} ${_date(invoice['due_date'])}',
      ),
    );
  }

  String _contactValue(Object? value, {required bool phone}) {
    final text = value?.toString().trim() ?? '';
    final placeholder = phone &&
        RegExp(r'^0+$').hasMatch(text.replaceAll(RegExp(r'[\s().-]'), ''));
    return text.isEmpty || placeholder ? 'Non renseigné' : text;
  }
}

class _ProfileData {
  const _ProfileData(
      this.customer, this.purchases, this.pending, this.balances);
  final Map<String, dynamic> customer;
  final List<Map<String, dynamic>> purchases;
  final List<Map<String, dynamic>> pending;
  final List<Map<String, dynamic>> balances;
}
