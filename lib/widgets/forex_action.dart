import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/role_service.dart';
import 'cash_count_grid.dart';

class ForexAction extends StatelessWidget {
  const ForexAction({super.key});

  @override
  Widget build(BuildContext context) {
    if (!RoleService.instance.hasPermission('finance.expenses.request')) {
      return const SizedBox.shrink();
    }
    return IconButton(
        icon: const Icon(Icons.currency_exchange),
        tooltip: 'Billetage de change',
        onPressed: () => showDialog<void>(
            context: context, builder: (_) => const _ForexDialog()));
  }
}

class _ForexDialog extends StatefulWidget {
  const _ForexDialog();
  @override
  State<_ForexDialog> createState() => _ForexDialogState();
}

class _ForexDialogState extends State<_ForexDialog> {
  final _client = Supabase.instance.client;
  late final _quote = _client
      .from('exchange_rates')
      .select('buyer_rate,seller_rate')
      .eq('currency_pair', 'USD/CDF')
      .maybeSingle();
  final usd = <int, int>{}, cdf = <int, int>{};
  bool buy = true, busy = false;
  String? error;

  Future<void> _submit() async {
    setState(() => busy = true);
    try {
      await _client.rpc('submit_forex_cash_request', params: {
        'p_buy_usd': buy,
        'p_received_notes': CashCountGrid.payload(buy ? usd : cdf),
        'p_given_notes': CashCountGrid.payload(buy ? cdf : usd),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Opération envoyée pour validation.')));
      Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error =
              'Opération refusée. Vérifiez le taux du jour et votre connexion.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>?>(
      future: _quote,
      builder: (_, snapshot) {
        final rate = snapshot.data?[buy ? 'buyer_rate' : 'seller_rate'] as num?;
        final usdCents = CashCountGrid.total(usd);
        final cdfCents = CashCountGrid.total(cdf);
        final expected = rate == null ? null : (usdCents * rate).round();
        return AlertDialog(
            title: const Text('Demander une opération de change'),
            scrollable: true,
            content: SizedBox(
                width: 430,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  DropdownButtonFormField<bool>(
                    initialValue: buy,
                    decoration:
                        const InputDecoration(labelText: 'Sens du change'),
                    items: const [
                      DropdownMenuItem(
                          value: true, child: Text('Acheter des USD')),
                      DropdownMenuItem(
                          value: false, child: Text('Vendre des USD'))
                    ],
                    onChanged: busy
                        ? null
                        : (value) {
                            if (value != null) setState(() => buy = value);
                          },
                  ),
                  if (expected == null)
                    const ListTile(
                        title: Text('Taux acheteur ou vendeur indisponible.'))
                  else ...[
                    CashCountGrid(
                        currency: 'USD',
                        counts: usd,
                        enabled: !busy,
                        title: buy ? 'Reçu' : 'Remis',
                        onChanged: (d, n) => setState(() => usd[d] = n)),
                    CashCountGrid(
                        currency: 'CDF',
                        counts: cdf,
                        enabled: !busy,
                        title: buy ? 'Remis' : 'Reçu',
                        onChanged: (d, n) => setState(() => cdf[d] = n)),
                    ListTile(
                        title: Text(
                            'Attendu · ${CashCountGrid.money(expected / 100, 'CDF')}'),
                        subtitle: Text(
                            'Taux · $rate CDF/USD\nÉcart · ${CashCountGrid.money((cdfCents - expected) / 100, 'CDF')}')),
                  ],
                  if (error != null) Text(error!),
                ])),
            actions: [
              TextButton(
                  onPressed: busy ? null : () => Navigator.pop(context),
                  child: const Text('Fermer')),
              FilledButton(
                  onPressed: busy ||
                          usdCents <= 0 ||
                          cdfCents <= 0 ||
                          expected != cdfCents
                      ? null
                      : _submit,
                  child: Text(busy ? 'Envoi…' : 'Envoyer pour validation')),
            ]);
      });
}
