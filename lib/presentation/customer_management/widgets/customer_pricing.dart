import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/product_service.dart';

Future<List<Map<String, dynamic>>> loadPricingDirectory(
    List<String> ids) async {
  if (ids.isEmpty) return [];
  final result = await Supabase.instance.client.rpc(
    'customer_pricing_directory',
    params: {'p_ids': ids},
  );
  return List<Map<String, dynamic>>.from(result as List);
}

String pricingLabel(Map<String, dynamic> data) {
  if (data['pending'] == true) return 'Proposition en attente';
  final count = data['negotiated_count'] as num? ?? 0;
  return count > 0 ? 'Négociés ($count)' : 'Tarifs catalogue';
}

class CustomerPricing extends StatefulWidget {
  const CustomerPricing({super.key, required this.customerId});

  final String customerId;

  @override
  State<CustomerPricing> createState() => _CustomerPricingState();
}

class _CustomerPricingState extends State<CustomerPricing> {
  late Future<Map<String, dynamic>?> _profile = _load();

  Future<Map<String, dynamic>?> _load() async {
    final directory = await loadPricingDirectory([widget.customerId]);
    if (directory.isEmpty) return null;
    final history = await Supabase.instance.client
        .from('customer_pricing_proposals')
        .select()
        .eq('customer_id', widget.customerId)
        .order('created_at', ascending: false)
        .limit(50);
    final activePrices = await Supabase.instance.client.rpc(
        'list_customer_packaged_prices',
        params: {'p_customer_id': widget.customerId});
    return {
      ...directory.single,
      'history': history,
      'activePrices': activePrices
    };
  }

  Future<void> _propose([Map<String, dynamic>? initialLine]) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ProposalForm(
          customerId: widget.customerId, initialLine: initialLine),
    );
    if (mounted && saved == true) {
      setState(() {
        _profile = _load();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>?>(
      future: _profile,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return TextButton(
            onPressed: () => setState(() {
              _profile = _load();
            }),
            child: const Text('Tarification indisponible. Réessayer'),
          );
        }
        final data = snapshot.data;
        if (data == null) return const SizedBox.shrink();
        final history =
            List<Map<String, dynamic>>.from(data['history'] as List);
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Grille tarifaire',
                    style: Theme.of(context).textTheme.titleMedium),
                Chip(label: Text(pricingLabel(data))),
                FilledButton.icon(
                  onPressed: _propose,
                  icon: const Icon(Icons.add),
                  label: const Text('Proposer une tarification négociée'),
                ),
                for (final line in List<Map<String, dynamic>>.from(
                    data['activePrices'] as List))
                  ListTile(
                    title: Text(_lineLabel(line)),
                    subtitle: Text(
                        'Catalogue · ${line['catalog_price'] ?? 'indisponible'} ${line['catalog_currency']}'),
                    trailing: IconButton(
                      tooltip: 'Proposer la suppression du tarif',
                      onPressed: () => _propose({...line, 'price': null}),
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                  ),
                if (history.isNotEmpty)
                  const Text('Historique des propositions'),
                for (final row in history)
                  _ProposalTile(
                      proposal: row,
                      canReview: data['can_approve'] == true,
                      onDecision: () => setState(() {
                            _profile = _load();
                          })),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ProposalForm extends StatefulWidget {
  const _ProposalForm({required this.customerId, this.initialLine});
  final String customerId;
  final Map<String, dynamic>? initialLine;

  @override
  State<_ProposalForm> createState() => _ProposalFormState();
}

class _ProposalFormState extends State<_ProposalForm> {
  final _reason = TextEditingController();
  late final _lines = <Map<String, dynamic>>[
    if (widget.initialLine case final line?) line,
  ];
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _add([Map<String, dynamic>? current]) async {
    final row = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PriceDialog(row: current),
    );
    if (!mounted || row == null) return;
    setState(() {
      final index = _lines.indexWhere((line) =>
          line['product_id'] == row['product_id'] &&
          line['sale_unit'] == row['sale_unit'] &&
          line['currency'] == row['currency']);
      if (index < 0) {
        _lines.add(row);
      } else {
        _lines[index] = row;
      }
    });
  }

  Future<void> _submit() async {
    if (_reason.text.trim().isEmpty || _lines.isEmpty) {
      setState(() => _error = 'Ajoutez un tarif et indiquez le motif.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.rpc('propose_customer_pricing', params: {
        'p_customer_id': widget.customerId,
        'p_lines': _lines,
        'p_reason': _reason.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.code == '42501'
              ? 'Vous ne pouvez pas proposer de tarif pour ce client.'
              : 'La proposition a été refusée. Vérifiez les lignes et réessayez.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Connexion indisponible. Réessayez.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            Text('Proposition tarifaire',
                style: Theme.of(context).textTheme.titleLarge),
            for (final line in _lines)
              ListTile(
                title: Text(_lineLabel(line)),
                onTap:
                    _saving || line['price'] == null ? null : () => _add(line),
                trailing: IconButton(
                  tooltip: 'Retirer le tarif',
                  onPressed: _saving
                      ? null
                      : () => setState(() => _lines.remove(line)),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ),
            OutlinedButton.icon(
              onPressed: _saving || _lines.length >= 50 ? null : _add,
              icon: const Icon(Icons.add),
              label: const Text('Ajouter un tarif'),
            ),
            TextField(
              controller: _reason,
              enabled: !_saving,
              maxLength: 1000,
              maxLines: 2,
              decoration:
                  const InputDecoration(labelText: 'Motif', counterText: ''),
            ),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            FilledButton(
              onPressed: _saving ? null : _submit,
              child: Text(_saving ? 'Envoi…' : 'Soumettre la proposition'),
            ),
          ],
        ),
      ),
    );
  }
}

String _lineLabel(Map<String, dynamic> row) {
  final amount = row['price'];
  final currency = row['currency'];
  final priceLabel = amount == null
      ? 'Suppression du tarif $currency'
      : "${NumberFormat.decimalPattern('fr').format(amount)} $currency";
  final previous = row['current_negotiated_price'];
  final old = previous is num
      ? "${NumberFormat.decimalPattern('fr').format(previous)} $currency"
      : 'Tarif catalogue';
  final comparison = row.containsKey('current_negotiated_price')
      ? '$old → $priceLabel'
      : priceLabel;
  return '${row['product_name']} · ${row['sale_unit']} · $comparison';
}

class PricingReviewQueue extends StatefulWidget {
  const PricingReviewQueue({super.key});
  @override
  State<PricingReviewQueue> createState() => _PricingReviewQueueState();
}

class _PricingReviewQueueState extends State<PricingReviewQueue> {
  late Future<List<Map<String, dynamic>>> _proposals = _load();

  Future<List<Map<String, dynamic>>> _load() async {
    final result = await Supabase.instance.client
        .rpc('list_pending_customer_pricing_proposals');
    return List<Map<String, dynamic>>.from(result as List);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Propositions tarifaires')),
      body: SafeArea(
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _proposals,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                  child: TextButton(
                onPressed: () => setState(() {
                  _proposals = _load();
                }),
                child: const Text('Chargement impossible. Réessayer'),
              ));
            }
            if (snapshot.data!.isEmpty) {
              return const Center(
                  child: Text('Aucune proposition en attente.'));
            }
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                for (final proposal in snapshot.data!)
                  _ProposalTile(
                      proposal: proposal,
                      canReview: true,
                      onDecision: () => setState(() {
                            _proposals = _load();
                          })),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ProposalTile extends StatefulWidget {
  const _ProposalTile(
      {required this.proposal,
      required this.canReview,
      required this.onDecision});
  final Map<String, dynamic> proposal;
  final bool canReview;
  final VoidCallback onDecision;

  @override
  State<_ProposalTile> createState() => _ProposalTileState();
}

class _ProposalTileState extends State<_ProposalTile> {
  bool _busy = false;

  Future<void> _decide(bool approve) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => _DecisionDialog(approve: approve),
    );
    if (!mounted || reason == null) return;
    setState(() => _busy = true);
    try {
      await Supabase.instance.client.rpc(
        approve
            ? 'approve_customer_pricing_proposal'
            : 'reject_customer_pricing_proposal',
        params: {
          'p_id': widget.proposal['id'],
          if (!approve) 'p_reason': reason,
        },
      );
      if (mounted) widget.onDecision();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Décision impossible. Actualisez la proposition.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.proposal;
    final status = switch (row['status']) {
      'approved' => 'Approuvée',
      'rejected' => 'Rejetée',
      _ => 'En attente',
    };
    return ExpansionTile(
      title: Text(row['company_name'] as String? ?? status),
      subtitle: Text(row['company_name'] == null
          ? row['reason'] as String
          : [
              '$status · ${row['reason']}',
              if (row['requester_name'] case final String name)
                'Demandeur · $name',
              if (row['created_at'] case final String date)
                'Soumise le ${DateTime.tryParse(date)?.toLocal().toString().substring(0, 16) ?? date}',
            ].join('\n')),
      children: [
        for (final line
            in List<Map<String, dynamic>>.from(row['proposed_lines'] as List))
          ListTile(title: Text(_lineLabel(line))),
        if (row['decision_reason'] case final String reason)
          ListTile(title: Text('Motif du rejet · $reason')),
        if (widget.canReview && row['status'] == 'pending_approval')
          Wrap(
            spacing: 12,
            children: [
              OutlinedButton(
                  onPressed: _busy ? null : () => _decide(false),
                  child: const Text('Rejeter')),
              FilledButton(
                  onPressed: _busy ? null : () => _decide(true),
                  child: const Text('Approuver')),
            ],
          ),
      ],
    );
  }
}

class _DecisionDialog extends StatefulWidget {
  const _DecisionDialog({required this.approve});
  final bool approve;

  @override
  State<_DecisionDialog> createState() => _DecisionDialogState();
}

class _DecisionDialogState extends State<_DecisionDialog> {
  String _reason = '';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
          widget.approve ? 'Approuver tous les tarifs ?' : 'Motif du rejet'),
      content: widget.approve
          ? const Text('Ces tarifs s’appliqueront aux prochaines ventes.')
          : TextField(
              autofocus: true,
              maxLength: 1000,
              decoration: const InputDecoration(
                  labelText: 'Motif obligatoire', counterText: ''),
              onChanged: (value) => setState(() => _reason = value.trim()),
            ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuler')),
        FilledButton(
          onPressed: widget.approve || _reason.isNotEmpty
              ? () => Navigator.pop(context, _reason)
              : null,
          child: Text(widget.approve ? 'Approuver' : 'Rejeter'),
        ),
      ],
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
      'product_name': row?['product_name'] ?? _product?['name'],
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
              const SizedBox(height: 12),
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
