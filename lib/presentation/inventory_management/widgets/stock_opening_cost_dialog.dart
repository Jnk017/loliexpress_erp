import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/inventory_service.dart';

class StockOpeningCostDialog extends StatefulWidget {
  const StockOpeningCostDialog({super.key, required this.candidates});

  final List<Map<String, dynamic>> candidates;

  @override
  State<StockOpeningCostDialog> createState() => _StockOpeningCostDialogState();
}

class _StockOpeningCostDialogState extends State<StockOpeningCostDialog> {
  final _form = GlobalKey<FormState>();
  Map<String, dynamic>? _stock;
  String _invoice = '';
  String _amount = '';
  int _quantity = 0;
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_saving || _form.currentState?.validate() != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await InventoryService.instance.setOpeningCost(
        stock: _stock!,
        invoiceReference: _invoice.trim(),
        invoiceAmountCdf: _amount,
        invoiceQuantity: _quantity,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = switch (error.code) {
          'P4202' =>
            'Le stock a changé ou doit être rapproché. Rouvrez ce formulaire.',
          'P4205' => 'Ce stock est déjà valorisé.',
          _ => 'Le coût d’ouverture n’a pas pu être enregistré.',
        };
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Le coût d’ouverture n’a pas pu être enregistré.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final stock = _stock;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('Coût d’ouverture du stock'),
        content: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                    'Utilisez le prix de la dernière palette facturée et sa quantité dans l’unité du stock.'),
                const SizedBox(height: 16),
                DropdownButtonFormField<Map<String, dynamic>>(
                  isExpanded: true,
                  decoration:
                      const InputDecoration(labelText: 'Produit et entrepôt'),
                  items: [
                    for (final row in widget.candidates)
                      DropdownMenuItem(
                        value: row,
                        child: Text(
                            '${row['product_name']} · ${row['warehouse_name']}',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  validator: (value) =>
                      value == null ? 'Sélectionnez un stock.' : null,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() => _stock = value),
                ),
                if (stock != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                        'Solde à valoriser : ${stock['quantity']} · Unité : ${stock['stock_unit']}'),
                  ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !_saving,
                  maxLength: 200,
                  decoration: const InputDecoration(
                      labelText: 'Référence de la facture', counterText: ''),
                  onChanged: (value) => _invoice = value,
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Saisissez une référence.'
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !_saving,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                      labelText: 'Prix facturé de la palette (CDF)'),
                  onChanged: (value) =>
                      _amount = value.trim().replaceAll(',', '.'),
                  validator: (_) =>
                      !RegExp(r'^\d{1,22}(?:\.\d{1,2})?$').hasMatch(_amount) ||
                              (double.tryParse(_amount) ?? 0) <= 0
                          ? 'Saisissez un montant positif.'
                          : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                      labelText: stock == null
                          ? 'Quantité facturée dans l’unité du stock'
                          : 'Quantité facturée (${stock['stock_unit']})'),
                  onChanged: (value) =>
                      _quantity = int.tryParse(value.trim()) ?? 0,
                  validator: (_) => _quantity < 1 || _quantity > 2147483647
                      ? 'Saisissez une quantité entière positive.'
                      : null,
                ),
                if (_error case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(message,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Enregistrement…' : 'Enregistrer'),
          ),
        ],
      ),
    );
  }
}
