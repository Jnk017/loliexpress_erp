import 'package:flutter/material.dart';

import '../services/currency_service.dart';

class QuickCurrencyConverterWidget extends StatefulWidget {
  const QuickCurrencyConverterWidget({super.key});

  @override
  State<QuickCurrencyConverterWidget> createState() =>
      _QuickCurrencyConverterWidgetState();
}

class _QuickCurrencyConverterWidgetState
    extends State<QuickCurrencyConverterWidget> {
  final _controller = TextEditingController();
  String _from = 'CDF';
  String _to = 'USD';
  late Future<double?> _rate =
      CurrencyService.instance.loadOfficialExchangeRate();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final amount = double.tryParse(_controller.text.replaceAll(',', '.')) ?? 0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Convertisseur rapide'),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Montant'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 8),
                _currencyDropdown(_from, (value) {
                  if (value != null) setState(() => _from = value);
                }),
                const SizedBox(width: 8),
                _currencyDropdown(_to, (value) {
                  if (value != null) setState(() => _to = value);
                }),
              ],
            ),
            const SizedBox(height: 8),
            FutureBuilder<double?>(
              future: _rate,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator();
                }
                final rate = snapshot.data;
                if (_from != _to && (rate == null || rate <= 0)) {
                  return TextButton(
                    onPressed: () => setState(() {
                      _rate =
                          CurrencyService.instance.loadOfficialExchangeRate();
                    }),
                    child: Text(snapshot.hasError
                        ? 'Taux indisponible · Réessayer'
                        : 'Taux USD/CDF non défini · Actualiser'),
                  );
                }
                final converted = _from == _to
                    ? amount
                    : _from == 'USD'
                        ? amount * rate!
                        : amount / rate!;
                return Text(
                  '${converted.toStringAsFixed(2)} $_to',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _currencyDropdown(String value, ValueChanged<String?> onChanged) {
    return DropdownButton<String>(
      value: value,
      items: CurrencyService.supportedCurrencies
          .map((currency) => DropdownMenuItem(
                value: currency,
                child: Text(currency),
              ))
          .toList(),
      onChanged: onChanged,
    );
  }
}
