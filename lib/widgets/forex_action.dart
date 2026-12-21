import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/request_id.dart';
import '../services/role_service.dart';
import 'cash_count_grid.dart';

Future<bool?> showCashExchangeDialog(
  BuildContext context, {
  bool execute = false,
}) async {
  if (!execute) {
    try {
      final ready = await Supabase.instance.client.rpc('can_submit_site_forex');
      if (!context.mounted) return null;
      if (ready != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Ouvrez les caisses CDF et USD du site et faites-les approuver avant de demander un change.',
            ),
          ),
        );
        return null;
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Impossible de vérifier les ouvertures des caisses. Réessayez.',
            ),
          ),
        );
      }
      return null;
    }
  }
  if (!context.mounted) return null;
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ForexDialog(execute: execute),
  );
}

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
      onPressed: () => showCashExchangeDialog(context),
    );
  }
}

class _ForexDialog extends StatefulWidget {
  const _ForexDialog({required this.execute});

  final bool execute;

  @override
  State<_ForexDialog> createState() => _ForexDialogState();
}

class _ForexDialogState extends State<_ForexDialog> {
  final _client = Supabase.instance.client;
  final _requestId = newRequestId();
  final _usdNotes = <int, int>{};
  final _cdfNotes = <int, int>{};
  late var _data = _load();
  String? _usdRegister;
  String? _cdfRegister;
  String _amount = '';
  bool _buy = true;
  bool _busy = false;
  String? _error;

  Future<(Map<String, dynamic>?, List<Map<String, dynamic>>)> _load() async {
    return (
      _client
          .from('exchange_rates')
          .select('buyer_rate,seller_rate')
          .eq('currency_pair', 'USD/CDF')
          .lte('effective_at', DateTime.now().toUtc().toIso8601String())
          .maybeSingle(),
      widget.execute
          ? _client
                .from('cash_registers')
                .select('id,name,currency,warehouse_id,current_balance')
                .eq('is_active', true)
                .isFilter('delivery_driver_id', null)
                .inFilter('currency', ['CDF', 'USD'])
                .not('warehouse_id', 'is', null)
                .order('name')
          : Future.value(<Map<String, dynamic>>[]),
    ).wait;
  }

  int? _parseCents() {
    final value = _amount
        .trim()
        .replaceAll(RegExp(r'\s'), '')
        .replaceAll(',', '.');
    if (!RegExp(r'^\d{1,12}(\.\d{1,2})?$').hasMatch(value)) return null;
    final parts = value.split('.');
    return int.parse(parts.first) * 100 +
        (parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0')));
  }

  Future<void> _submit(num rate, int usdCents) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final notes = {
        'p_buy_usd': _buy,
        'p_received_notes': CashCountGrid.payload(_buy ? _usdNotes : _cdfNotes),
        'p_given_notes': CashCountGrid.payload(_buy ? _cdfNotes : _usdNotes),
      };
      if (widget.execute) {
        await _client.rpc(
          'execute_dashboard_cash_exchange',
          params: {
            ...notes,
            'p_request_id': _requestId,
            'p_expected_rate': rate,
            'p_usd_amount': usdCents / 100,
            'p_usd_register': _usdRegister,
            'p_cdf_register': _cdfRegister,
          },
        );
      } else {
        await _client.rpc('submit_forex_cash_request', params: notes);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.execute
                ? 'Conversion enregistrée dans les deux caisses.'
                : 'Opération envoyée pour validation.',
          ),
        ),
      );
      Navigator.pop(context, true);
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = switch (error.message) {
          'Taux modifié. Actualisez la cotation.' ||
          'Le billetage ne correspond pas au taux actuel' =>
            'Le taux a changé. Actualisez la cotation et vérifiez le billetage.',
          'Le coût moyen USD de la caisse doit être rapproché' =>
            'Rapprochez le coût moyen USD de la caisse avant la conversion.',
          'Sélectionnez deux caisses actives du même site' =>
            'Sélectionnez deux caisses actives du même site.',
          'Solde USD insuffisant' =>
            'Le solde de la caisse USD est insuffisant.',
          'Cash register unavailable or insufficient balance' =>
            'Une caisse est indisponible ou son solde est insuffisant.',
          _ => 'La conversion n’a pas pu être enregistrée.',
        };
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Enregistrement non confirmé. Réessayez.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _refreshQuote() => setState(() {
    _error = null;
    _usdRegister = null;
    _cdfRegister = null;
    _data = _load();
  });

  Widget _registerField(
    String currency,
    List<Map<String, dynamic>> accounts,
    String? value,
    ValueChanged<String?> onChanged,
  ) {
    return DropdownButtonFormField<String>(
      key: ValueKey((currency, value)),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: 'Caisse $currency'),
      items: [
        for (final account in accounts)
          DropdownMenuItem(
            value: account['id'] as String,
            child: Text(
              "${account['name']} · ${CashCountGrid.money(account['current_balance'] as num, currency)}",
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _busy || accounts.isEmpty ? null : onChanged,
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _data,
    builder: (_, snapshot) {
      final (quote, accounts) =
          snapshot.data ?? (null, const <Map<String, dynamic>>[]);
      final rate = quote?[_buy ? 'buyer_rate' : 'seller_rate'] as num?;
      final usd = CashCountGrid.total(_usdNotes);
      final cdf = CashCountGrid.total(_cdfNotes);
      final amount = widget.execute ? _parseCents() : usd;
      final expected = rate == null || amount == null
          ? null
          : (amount * rate).round();
      final usdAccounts = accounts
          .where((row) => row['currency'] == 'USD')
          .toList();
      final selected = usdAccounts
          .where((row) => row['id'] == _usdRegister)
          .firstOrNull;
      final cdfAccounts = accounts
          .where(
            (row) =>
                row['currency'] == 'CDF' &&
                row['warehouse_id'] == selected?['warehouse_id'],
          )
          .toList();
      final canSubmit =
          !_busy &&
          rate != null &&
          amount != null &&
          amount > 0 &&
          usd == amount &&
          cdf > 0 &&
          expected == cdf &&
          (!widget.execute || (_usdRegister != null && _cdfRegister != null));

      return PopScope(
        canPop: !_busy,
        child: Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 478),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    widget.execute
                        ? 'Convertir une devise'
                        : 'Demander une opération de change',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 16),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          DropdownButtonFormField<bool>(
                            initialValue: _buy,
                            decoration: const InputDecoration(
                              labelText: 'Sens du change',
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: true,
                                child: Text('Acheter des USD'),
                              ),
                              DropdownMenuItem(
                                value: false,
                                child: Text('Vendre des USD'),
                              ),
                            ],
                            onChanged: _busy
                                ? null
                                : (value) {
                                    if (value != null) {
                                      setState(() {
                                        _buy = value;
                                        _error = null;
                                      });
                                    }
                                  },
                          ),
                          if (snapshot.connectionState != ConnectionState.done)
                            const LinearProgressIndicator()
                          else if (rate == null)
                            const Text('Taux acheteur ou vendeur indisponible.')
                          else ...[
                            if (widget.execute) ...[
                              const SizedBox(height: 12),
                              TextField(
                                enabled: !_busy,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: const InputDecoration(
                                  labelText: 'Montant en USD',
                                ),
                                onChanged: (value) =>
                                    setState(() => _amount = value),
                              ),
                              const SizedBox(height: 12),
                              _registerField(
                                'USD',
                                usdAccounts,
                                _usdRegister,
                                (value) => setState(() {
                                  _usdRegister = value;
                                  _cdfRegister = null;
                                }),
                              ),
                              const SizedBox(height: 12),
                              _registerField(
                                'CDF',
                                cdfAccounts,
                                _cdfRegister,
                                (value) => setState(() => _cdfRegister = value),
                              ),
                              if (usdAccounts.isEmpty ||
                                  (_usdRegister != null && cdfAccounts.isEmpty))
                                const Text(
                                  'Deux caisses actives du même site sont nécessaires.',
                                ),
                            ],
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                expected == null
                                    ? 'Saisissez le montant USD'
                                    : 'Montant converti · ${CashCountGrid.money(expected / 100, 'CDF')}',
                              ),
                              subtitle: Text(
                                'Taux appliqué · ${CashCountGrid.money(rate, 'CDF')}/USD'
                                '${expected == null ? '' : '\nÉcart CDF · ${CashCountGrid.money((cdf - expected) / 100, 'CDF')}'}'
                                '${amount == null || usd == amount ? '' : '\nLe billetage USD doit correspondre au montant indiqué.'}',
                              ),
                            ),
                            CashCountGrid(
                              currency: 'USD',
                              counts: _usdNotes,
                              enabled: !_busy,
                              title: _buy ? 'Reçu' : 'Remis',
                              onChanged: (d, n) =>
                                  setState(() => _usdNotes[d] = n),
                            ),
                            CashCountGrid(
                              currency: 'CDF',
                              counts: _cdfNotes,
                              enabled: !_busy,
                              title: _buy ? 'Remis' : 'Reçu',
                              onChanged: (d, n) =>
                                  setState(() => _cdfNotes[d] = n),
                            ),
                          ],
                          if (_error case final error?)
                            Text(
                              error,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          if (widget.execute || rate == null)
                            TextButton.icon(
                              onPressed:
                                  _busy ||
                                      snapshot.connectionState !=
                                          ConnectionState.done
                                  ? null
                                  : _refreshQuote,
                              icon: const Icon(Icons.refresh),
                              label: const Text('Actualiser la cotation'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OverflowBar(
                    spacing: 8,
                    alignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: _busy ? null : () => Navigator.pop(context),
                        child: const Text('Fermer'),
                      ),
                      FilledButton(
                        onPressed: canSubmit
                            ? () => _submit(rate, amount)
                            : null,
                        child: Text(
                          _busy
                              ? 'Enregistrement…'
                              : widget.execute
                              ? 'Enregistrer la conversion'
                              : 'Envoyer pour validation',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
