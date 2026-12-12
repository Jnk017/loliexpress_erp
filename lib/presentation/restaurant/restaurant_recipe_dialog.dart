import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

class RestaurantRecipeDialog extends StatefulWidget {
  const RestaurantRecipeDialog(
      {super.key, required this.ingredients, this.recipe});

  final List<Map<String, dynamic>> ingredients;
  final Map<String, dynamic>? recipe;

  @override
  State<RestaurantRecipeDialog> createState() => _RestaurantRecipeDialogState();
}

class _RestaurantRecipeDialogState extends State<RestaurantRecipeDialog> {
  final _form = GlobalKey<FormState>();
  late final List<_IngredientDraft> _lines;
  late String _name;
  late String _price;
  late String _currency;

  @override
  void initState() {
    super.initState();
    final recipe = widget.recipe;
    _name = recipe?['name'] as String? ?? '';
    _price = recipe?['price']?.toString() ?? '';
    _currency = recipe?['currency'] as String? ?? 'CDF';
    _lines = [
      for (final row in recipe?['lines'] as List? ?? [])
        _IngredientDraft(
            productId: row['product_id'] as String?,
            quantity: row['quantity'].toString()),
    ];
    if (_lines.isEmpty) _lines.add(_IngredientDraft());
  }

  Map<String, dynamic>? _product(String? id) =>
      widget.ingredients.where((row) => row['id'] == id).firstOrNull;

  void _submit() {
    if (_form.currentState?.validate() != true) return;
    Navigator.pop(context, {
      'p_dish_id': widget.recipe?['dish_id'],
      'p_name': _name,
      'p_price': _price,
      'p_currency': _currency,
      'p_ingredients': [
        for (final line in _lines)
          {
            'product_id': line.productId,
            'quantity': int.parse(line.quantity),
            'stock_unit': _product(line.productId)!['stock_unit'],
          },
      ],
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.recipe == null
            ? 'Nouvelle recette'
            : 'Nouvelle version de recette'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Form(
              key: _form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    initialValue: _name,
                    maxLength: 120,
                    decoration: const InputDecoration(
                        labelText: 'Nom du plat', counterText: ''),
                    onChanged: (value) => _name = value.trim(),
                    validator: (_) =>
                        _name.isEmpty ? 'Indiquez le nom du plat.' : null,
                  ),
                  const SizedBox(height: AppTheme.spaceMedium),
                  TextFormField(
                    initialValue: _price,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration:
                        const InputDecoration(labelText: 'Prix par plat'),
                    onChanged: (value) =>
                        _price = value.trim().replaceAll(',', '.'),
                    validator: (_) =>
                        !RegExp(r'^\d{1,10}(?:\.\d{1,2})?$').hasMatch(_price) ||
                                (double.tryParse(_price) ?? 0) <= 0
                            ? 'Indiquez un prix positif.'
                            : null,
                  ),
                  const SizedBox(height: AppTheme.spaceMedium),
                  DropdownButtonFormField<String>(
                    initialValue: _currency,
                    decoration: const InputDecoration(labelText: 'Devise'),
                    items: const [
                      DropdownMenuItem(value: 'CDF', child: Text('CDF')),
                      DropdownMenuItem(value: 'USD', child: Text('USD')),
                    ],
                    onChanged: (value) => _currency = value ?? 'CDF',
                  ),
                  const SizedBox(height: AppTheme.spaceLarge),
                  Text('Intrants pour un plat',
                      style: Theme.of(context).textTheme.titleMedium),
                  for (final line in _lines)
                    Padding(
                      key: ObjectKey(line),
                      padding: const EdgeInsets.only(top: AppTheme.spaceMedium),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  isExpanded: true,
                                  initialValue: _product(line.productId)?['id']
                                      as String?,
                                  decoration: const InputDecoration(
                                      labelText: 'Intrant'),
                                  items: [
                                    for (final row in widget.ingredients)
                                      DropdownMenuItem(
                                        value: row['id'] as String,
                                        child: Text(
                                            "${row['name']} · ${row['stock_unit']}",
                                            overflow: TextOverflow.ellipsis),
                                      ),
                                  ],
                                  onChanged: (value) =>
                                      setState(() => line.productId = value),
                                  validator: (value) {
                                    if (value == null) {
                                      return 'Choisissez un intrant.';
                                    }
                                    if (_lines.any((other) =>
                                        !identical(line, other) &&
                                        other.productId == value)) {
                                      return 'Cet intrant est déjà saisi.';
                                    }
                                    return null;
                                  },
                                ),
                              ),
                              IconButton(
                                tooltip: 'Retirer l’intrant',
                                icon: const Icon(Icons.close),
                                onPressed: _lines.length == 1
                                    ? null
                                    : () => setState(() => _lines.remove(line)),
                              ),
                            ],
                          ),
                          const SizedBox(height: AppTheme.spaceSmall),
                          TextFormField(
                            initialValue: line.quantity,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText:
                                  'Quantité (${_product(line.productId)?['stock_unit'] ?? 'unité de stock'})',
                            ),
                            onChanged: (value) => line.quantity = value.trim(),
                            validator: (_) {
                              final amount = int.tryParse(line.quantity);
                              return amount == null ||
                                      amount < 1 ||
                                      amount > 2147483647
                                  ? 'Indiquez une quantité entière positive.'
                                  : null;
                            },
                          ),
                        ],
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: _lines.length >= 100
                          ? null
                          : () =>
                              setState(() => _lines.add(_IngredientDraft())),
                      icon: const Icon(Icons.add),
                      label: const Text('Ajouter un intrant'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler')),
          FilledButton(onPressed: _submit, child: const Text('Enregistrer')),
        ],
      );
}

class _IngredientDraft {
  _IngredientDraft({this.productId, this.quantity = ''});

  String? productId;
  String quantity;
}
