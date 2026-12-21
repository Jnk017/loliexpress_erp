import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/expense_service.dart';
import '../../../widgets/cash_count_grid.dart';

class ExpensePaymentDialog extends StatefulWidget {
  const ExpensePaymentDialog({
    super.key,
    required this.expenseId,
    required this.amount,
    required this.currency,
    required this.service,
    this.requireCashCount = false,
    this.nonCashOnly = false,
  });

  final String expenseId;
  final num amount;
  final String currency;
  final ExpenseService service;
  final bool requireCashCount;
  final bool nonCashOnly;

  @override
  State<ExpensePaymentDialog> createState() => _ExpensePaymentDialogState();
}

class _ExpensePaymentDialogState extends State<ExpensePaymentDialog> {
  late Future<List<Map<String, dynamic>>> _accounts = _load();
  String? _accountKey;
  String? _error;
  bool _paying = false;
  final _notes = <int, int>{};
  String _reference = '';

  bool get _validReference =>
      !widget.nonCashOnly || _reference.trim().isNotEmpty;

  Future<List<Map<String, dynamic>>> _load() =>
      widget.service.getPaymentAccounts(widget.expenseId).then(
            (rows) => widget.requireCashCount
                ? rows.where((row) => row['kind'] == 'cash').toList()
                : widget.nonCashOnly
                    ? rows.where((row) => row['kind'] == 'bank').toList()
                    : rows,
          );

  String _key(Map<String, dynamic> account) =>
      "${account['kind']}:${account['id']}";

  String _money(num amount, String currency) {
    final digits =
        amount == amount.roundToDouble() && currency == 'CDF' ? 0 : 2;
    return '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: digits).format(amount)} $currency';
  }

  String? _unavailable(Map<String, dynamic> account) {
    final amount = account['payment_amount'] as num?;
    final balance = account['balance'] as num?;
    if (amount == null) return 'Taux de change indisponible';
    if (amount <= 0 || amount >= 1e16) return 'Montant hors limites';
    if (balance == null || balance < amount) return 'Solde insuffisant';
    return null;
  }

  bool _validCashCount(Map<String, dynamic> account) =>
      !widget.requireCashCount ||
      CashCountGrid.total(_notes) ==
          ((account['payment_amount'] as num? ?? 0) * 100).round();

  Future<void> _pay(Map<String, dynamic> account) async {
    if (_paying ||
        _unavailable(account) != null ||
        !_validCashCount(account) ||
        !_validReference) {
      return;
    }
    setState(() {
      _paying = true;
      _error = null;
    });
    try {
      if (widget.requireCashCount) {
        await widget.service.confirmPersonnelCashPayment(
          widget.expenseId,
          account,
          CashCountGrid.payload(_notes),
        );
      } else if (widget.nonCashOnly) {
        await widget.service.settleNonCashExpense(
          widget.expenseId,
          account,
          _reference,
        );
      } else {
        await widget.service.markAsPaid(widget.expenseId, account);
      }
      if (mounted) {
        setState(() => _paying = false);
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _paying = false;
        _accountKey = null;
        _notes.clear();
        _accounts = _load();
        _error = error is PostgrestException && error.code == '42501'
            ? 'Vous ne pouvez pas payer cette dépense avec ce compte.'
            : 'Paiement non confirmé. Vérifiez le solde et le nouveau montant avant de réessayer.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_paying,
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _accounts,
          builder: (context, snapshot) {
            final rows = snapshot.connectionState == ConnectionState.done
                ? snapshot.data
                : null;
            final account =
                rows?.where((row) => _key(row) == _accountKey).firstOrNull;
            final payment = account?['payment_amount'] as num?;
            final rate = account?['rate'] as num?;
            final theme = Theme.of(context);

            return AlertDialog(
              title: const Text('Marquer la dépense payée'),
              scrollable: true,
              content: SizedBox(
                width: 380,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Dépense : ${_money(widget.amount, widget.currency)}'),
                    if (widget.nonCashOnly)
                      TextField(
                        enabled: !_paying,
                        maxLength: 160,
                        decoration: const InputDecoration(
                          labelText: 'Référence du règlement',
                          counterText: '',
                        ),
                        onChanged: (value) =>
                            setState(() => _reference = value),
                      ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    const SizedBox(height: 12),
                    if (snapshot.connectionState != ConnectionState.done)
                      const LinearProgressIndicator()
                    else if (snapshot.hasError)
                      TextButton.icon(
                        onPressed: () => setState(() => _accounts = _load()),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Comptes indisponibles · Réessayer'),
                      )
                    else if (rows?.isEmpty ?? true)
                      const Text(
                        'Aucun compte actif accessible pour cette dépense.',
                      )
                    else
                      DropdownButtonFormField<String>(
                        key: ValueKey(_accountKey),
                        initialValue: _accountKey,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Compte à débiter',
                        ),
                        items: [
                          for (final row in rows!)
                            DropdownMenuItem(
                              value: _key(row),
                              child: Text(
                                "${row['name']} · ${row['currency']}",
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _paying
                            ? null
                            : (value) => setState(() {
                                  _accountKey = value;
                                  _notes.clear();
                                }),
                      ),
                    if (account != null) ...[
                      const SizedBox(height: 12),
                      if (account['balance'] case final num balance)
                        Text(
                          'Solde : ${_money(balance, account['currency'] as String)}',
                        ),
                      if (payment != null)
                        Text(
                          'Montant à débiter : ${_money(payment, account['currency'] as String)}',
                          style: theme.textTheme.titleSmall,
                        ),
                      if (rate != null)
                        Text(
                          'Taux ${widget.currency == 'USD' ? 'vendeur' : 'acheteur'} : '
                          '${NumberFormat.decimalPattern('fr').format(rate)} CDF/USD',
                        ),
                      if (widget.requireCashCount)
                        CashCountGrid(
                          key: ValueKey(_accountKey),
                          currency: account['currency'] as String,
                          title: 'Billetage décaissé',
                          counts: _notes,
                          enabled: !_paying,
                          onChanged: (value, count) =>
                              setState(() => _notes[value] = count),
                        ),
                      if (_unavailable(account) case final String message)
                        Text(
                          message,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _paying ? null : () => Navigator.pop(context),
                  child: const Text('Annuler'),
                ),
                FilledButton(
                  onPressed: _paying ||
                          account == null ||
                          _unavailable(account) != null ||
                          !_validCashCount(account) ||
                          !_validReference
                      ? null
                      : () => _pay(account),
                  child: Text(_paying ? 'Paiement…' : 'Confirmer le paiement'),
                ),
              ],
            );
          },
        ),
      );
}
