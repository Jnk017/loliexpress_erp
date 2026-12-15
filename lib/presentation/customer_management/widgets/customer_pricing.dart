import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/product_service.dart';

class CustomerPricing extends StatefulWidget {
  const CustomerPricing({super.key, required this.customerId});

  final String customerId;

  @override
  State<CustomerPricing> createState() => _CustomerPricingState();
}

class _CustomerPricingState extends State<CustomerPricing> {
  late Future<List<Map<String, dynamic>>> _prices;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _prices = _load();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final result = await Supabase.instance.client.rpc(
      'list_customer_packaged_prices',
      params: {'p_customer_id': widget.customerId},
    );
    return List<Map<String, dynamic>>.from(result as List);
  }

  void _refresh() {
    final prices = _load();
    setState(() {
      _prices = prices;
    });
  }

  Future<void> _edit([Map<String, dynamic>? row]) async {
    final pricing = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PriceDialog(row: row),
    );
    if (mounted && pricing != null) await _save(pricing);
  }

  Future<void> _remove(Map<String, dynamic> row) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Supprimer le tarif négocié ?'),
        content: const Text(
            'Les prochaines ventes utiliseront le tarif restant applicable ou le prix catalogue.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Supprimer')),
        ],
      ),
    );
    if (mounted && confirmed == true) await _save({...row, 'price': null});
  }

  Future<void> _save(Map<String, dynamic> row) async {
    setState(() => _saving = true);
    final legacy = row['legacy'] == true;
    try {
      await Supabase.instance.client.rpc(
        legacy ? 'set_customer_product_price' : 'set_customer_packaged_price',
        params: {
          'p_customer_id': widget.customerId,
          'p_product_id': row['product_id'],
          'p_currency': row['currency'],
          if (!legacy) 'p_unit': row['sale_unit'],
          (legacy ? 'p_unit_price' : 'p_price'): row['price'],
        },
      );
      if (mounted) _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Impossible d’enregistrer ce tarif. Vérifiez le conditionnement et vos droits.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _money(Object? amount, Object? currency) => amount is num
      ? '${NumberFormat.decimalPattern('fr').format(amount)} $currency'
      : 'Indisponible';

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Grille tarifaire',
              style: Theme.of(context).textTheme.titleMedium),
          TextButton.icon(
            onPressed: _saving ? null : () => _edit(),
            icon: const Icon(Icons.add),
            label: const Text('Ajouter un tarif'),
          ),
          if (_saving) const LinearProgressIndicator(),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _prices,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              if (snapshot.hasError) {
                return TextButton(
                  onPressed: _refresh,
                  child: const Text('Grille indisponible. Réessayer'),
                );
              }
              final rows = snapshot.data ?? const [];
              if (rows.isEmpty) return const Text('Aucun tarif négocié.');
              return Column(children: [
                for (final row in rows)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${row['product_name']} · ${row['sale_unit']}'),
                    subtitle: Text(
                      'Négocié · ${_money(row['price'], row['currency'])}\n'
                      'Catalogue · ${_money(row['catalog_price'], row['catalog_currency'])}'
                      '${row['legacy'] == true ? '\nTarif historique par unité de base' : ''}',
                    ),
                    trailing: PopupMenuButton<String>(
                      tooltip: 'Actions du tarif',
                      enabled: !_saving,
                      onSelected: (action) =>
                          action == 'edit' ? _edit(row) : _remove(row),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('Modifier')),
                        PopupMenuItem(
                            value: 'delete', child: Text('Supprimer')),
                      ],
                    ),
                  ),
              ]);
            },
          ),
        ]),
      ),
    );
  }
}

class _PriceDialog extends StatefulWidget {
  const _PriceDialog({this.row});

  final Map<String, dynamic>? row;

  @override
  State<_PriceDialog> createState() => _PriceDialogState();
}

class _PriceDialogState extends State<_PriceDialog> {
  final _form = GlobalKey<FormState>();
  final _search = TextEditingController();
  late final _amount =
      TextEditingController(text: widget.row?['price']?.toString());
  late String _currency = widget.row?['currency'] as String? ?? 'CDF';
  Map<String, dynamic>? _product;
  String? _unit;
  Future<List<Map<String, dynamic>>>? _results;

  @override
  void dispose() {
    _search.dispose();
    _amount.dispose();
    super.dispose();
  }

  List<String> get _units {
    final base = _product?['unit_of_measure'] as String? ?? 'pièce';
    final packaging = _product?['inventory_packaging'] as Map?;
    final units = packaging?['base_unit'] == base
        ? (packaging?['packages'] as Map?)
        : null;
    return [
      base,
      if (units != null)
        ...units.keys.whereType<String>().where((unit) => unit != base)
    ];
  }

  num? get _price => num.tryParse(_amount.text.trim().replaceAll(',', '.'));

  void _submit() {
    if (!(_form.currentState?.validate() ?? false)) return;
    final row = widget.row;
    if (row == null && (_product == null || _unit == null)) return;
    Navigator.pop(context, {
      'product_id': row?['product_id'] ?? _product?['id'],
      'sale_unit': row?['sale_unit'] ?? _unit,
      'currency': _currency,
      'price': _price,
      'legacy': row?['legacy'] == true,
    });
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    return AlertDialog(
      title:
          Text(row == null ? 'Ajouter un tarif négocié' : 'Modifier le tarif'),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (row != null)
            Text('${row['product_name']} · ${row['sale_unit']} · $_currency')
          else ...[
            TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                labelText: 'Rechercher un produit',
                suffixIcon: IconButton(
                    tooltip: 'Rechercher',
                    icon: const Icon(Icons.search),
                    onPressed: _find),
              ),
              onSubmitted: (_) => _find(),
            ),
            if (_results != null)
              FutureBuilder<List<Map<String, dynamic>>>(
                future: _results,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const LinearProgressIndicator();
                  }
                  if (snapshot.hasError) {
                    return const Text('Recherche indisponible.');
                  }
                  final rows = snapshot.data ?? const [];
                  if (rows.isEmpty) return const Text('Aucun produit trouvé.');
                  return Column(children: [
                    for (final product in rows)
                      ListTile(
                        title: Text(product['name'] as String),
                        subtitle: Text(product['sku']?.toString() ?? ''),
                        onTap: () => setState(() {
                          _product = product;
                          _unit = _units.first;
                          _results = null;
                        }),
                      ),
                  ]);
                },
              ),
            if (_product != null) ...[
              Text(_product!['name'] as String),
              DropdownButtonFormField<String>(
                key: ValueKey(_product!['id']),
                initialValue: _unit,
                decoration: const InputDecoration(labelText: 'Conditionnement'),
                items: [
                  for (final unit in _units)
                    DropdownMenuItem(value: unit, child: Text(unit))
                ],
                onChanged: (unit) => setState(() => _unit = unit),
              ),
            ],
            DropdownButtonFormField<String>(
              initialValue: _currency,
              decoration: const InputDecoration(labelText: 'Devise'),
              items: const [
                DropdownMenuItem(value: 'CDF', child: Text('CDF')),
                DropdownMenuItem(value: 'USD', child: Text('USD')),
              ],
              onChanged: (value) => setState(() => _currency = value!),
            ),
          ],
          TextFormField(
            controller: _amount,
            decoration: const InputDecoration(labelText: 'Prix négocié'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (value) => RegExp(r'^\d+(?:[.,]\d{1,2})?$')
                        .hasMatch(value?.trim() ?? '') &&
                    (_price ?? -1) >= 0 &&
                    (_price ?? double.infinity) <= 9999999999.99
                ? null
                : 'Saisissez un prix positif ou nul, avec deux décimales maximum.',
          ),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler')),
        FilledButton(
            onPressed: row != null || _product != null ? _submit : null,
            child: const Text('Enregistrer')),
      ],
    );
  }

  void _find() {
    final search = _search.text.trim();
    if (search.isEmpty) return;
    final results = ProductService.instance
        .getProducts(search: search, activeOnly: true, limit: 8);
    setState(() {
      _results = results;
    });
  }
}
