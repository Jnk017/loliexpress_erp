import '../../widgets/session_account_action.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../theme/app_theme.dart';
import '../../widgets/screen_state_view.dart';
import '../../widgets/treasury_account_picker.dart';
import 'restaurant_recipe_dialog.dart';

class RestaurantScreen extends StatefulWidget {
  const RestaurantScreen({super.key});

  @override
  State<RestaurantScreen> createState() => _RestaurantScreenState();
}

class _RestaurantScreenState extends State<RestaurantScreen> {
  final _client = Supabase.instance.client;
  late Future<Map<String, dynamic>> _data;
  bool _pending = false;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  Future<Map<String, dynamic>> _load() async => Map<String, dynamic>.from(
      await _client.rpc('get_restaurant_pilot') as Map);

  void _refresh() => setState(() => _data = _load());

  Future<void> _run(Future<void> Function() task) async {
    if (_pending) return;
    setState(() => _pending = true);
    try {
      await task();
      if (mounted) _refresh();
    } on PostgrestException catch (error) {
      if (mounted) {
        _notify(switch (error.code) {
          '42501' =>
            'Vous ne pouvez pas effectuer cette opération sur ce site.',
          '23505' =>
            'Une cuisine porte déjà ce nom. Sélectionnez le site existant.',
          '22023' => 'Vérifiez le site et le nom de la cuisine.',
          'P4301' => 'Sélectionnez un entrepôt Cuisine actif.',
          'P4302' => 'Stock cuisine insuffisant, incompatible ou à rapprocher.',
          'P4303' => 'Valorisez les intrants dans Stock avant de les préparer.',
          'P4304' => 'L’action ne correspond plus au statut du ticket.',
          _ =>
            'L’opération n’a pas été confirmée. Actualisez avant de poursuivre.',
        });
      }
    } catch (_) {
      if (mounted) {
        _notify(
            'L’opération n’a pas été confirmée. Actualisez avant de poursuivre.');
      }
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  void _notify(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(message),
        showCloseIcon: true,
      ));
  }

  Future<String?> _prompt(String title, String label, int limit) async {
    var value = '';
    return showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: TextField(
          decoration: InputDecoration(labelText: label),
          maxLength: limit,
          buildCounter: (_,
                  {required currentLength, required isFocused, maxLength}) =>
              null,
          onChanged: (text) => value = text.trim(),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler')),
          FilledButton(
            onPressed: () {
              if (value.isNotEmpty) Navigator.pop(dialog, value);
            },
            child: const Text('Valider'),
          ),
        ],
      ),
    );
  }

  Future<void> _newKitchen() async {
    const separate = 'distinct';
    late final List<Map<String, dynamic>> sites;
    late final bool canCreateSeparate;
    try {
      final (rows, globalAccess) = await (
        _client.rpc('list_restaurant_sites'),
        _client.rpc('has_global_warehouse_access'),
      ).wait;
      sites = List<Map<String, dynamic>>.from(rows as List)
          .where((row) => row['stock_purpose'] == 'resale')
          .toList();
      canCreateSeparate = globalAccess == true;
    } catch (_) {
      if (mounted) _notify('Impossible de charger les sites. Réessayez.');
      return;
    }
    if (!mounted) return;
    String? site;
    var name = '';
    final selected = await showDialog<(String, String)>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Nouvel entrepôt Cuisine'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              decoration:
                  const InputDecoration(labelText: 'Site de rattachement'),
              items: [
                for (final row in sites)
                  DropdownMenuItem(
                      value: row['id'] as String,
                      child: Text(row['name'] as String)),
                if (canCreateSeparate)
                  const DropdownMenuItem(
                      value: separate, child: Text('Site distinct')),
              ],
              onChanged: (value) => update(() => site = value),
            ),
            if (site == separate)
              TextField(
                maxLength: 120,
                decoration: const InputDecoration(
                    labelText: 'Nom de la cuisine', counterText: ''),
                onChanged: (value) => update(() => name = value.trim()),
              ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Annuler')),
            FilledButton(
              onPressed: site == null || (site == separate && name.isEmpty)
                  ? null
                  : () => Navigator.pop(dialog, (site!, name)),
              child: const Text('Valider'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null) return;
    await _run(() async {
      if (selected.$1 == separate) {
        await _client
            .rpc('create_kitchen_warehouse', params: {'p_name': selected.$2});
      } else {
        await _client.rpc('attach_restaurant_kitchen',
            params: {'p_site_id': selected.$1});
      }
      if (mounted) _notify('Cuisine disponible.');
    });
  }

  Future<void> _editRecipe(List<Map<String, dynamic>> ingredients,
      [Map<String, dynamic>? recipe]) async {
    final values = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) =>
          RestaurantRecipeDialog(ingredients: ingredients, recipe: recipe),
    );
    if (!mounted || values == null) return;
    await _run(() async {
      await _client.rpc('save_restaurant_recipe', params: values);
    });
  }

  Future<void> _order(List<Map<String, dynamic>> recipes,
      List<Map<String, dynamic>> kitchens) async {
    final requestId = newRequestId();
    String? recipe;
    String? kitchen;
    var quantity = 1;
    final values = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Nouveau ticket restaurant'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _choices('Plat', recipes, 'name', (value) => recipe = value),
              const SizedBox(height: AppTheme.spaceMedium),
              _choices('Entrepôt Cuisine', kitchens, 'name',
                  (value) => kitchen = value),
              const SizedBox(height: AppTheme.spaceMedium),
              TextFormField(
                initialValue: '1',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Nombre de plats'),
                onChanged: (value) =>
                    quantity = int.tryParse(value.trim()) ?? 0,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler')),
          FilledButton(
            onPressed: () {
              if (recipe == null ||
                  kitchen == null ||
                  quantity < 1 ||
                  quantity > 2147483647) {
                _notify(
                    'Sélectionnez un plat, une cuisine et une quantité valide.');
                return;
              }
              Navigator.pop(dialog, {
                'p_request_id': requestId,
                'p_recipe_id': recipe,
                'p_warehouse_id': kitchen,
                'p_quantity': quantity,
              });
            },
            child: const Text('Créer le ticket'),
          ),
        ],
      ),
    );
    if (!mounted || values == null) return;
    await _run(() async {
      await _client.rpc('create_restaurant_ticket', params: values);
    });
  }

  Widget _choices(String label, List<Map<String, dynamic>> rows, String name,
          ValueChanged<String?> onChanged) =>
      DropdownButtonFormField<String>(
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final row in rows)
            DropdownMenuItem(
                value: row['id'] as String,
                child:
                    Text(row[name] as String, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: onChanged,
      );

  Future<void> _transition(Map<String, dynamic> ticket, String action) async {
    TreasuryAccount? account;
    String? reason;
    if (action == 'sell') {
      account = await pickTreasuryAccount(context, ticket['currency'] as String,
          incoming: true, includeMobileMoney: true);
      if (!mounted || account == null) return;
    } else if (action == 'lose') {
      reason = await _prompt(
          'Déclarer une perte restaurant', 'Motif de la perte', 250);
      if (!mounted || reason == null) return;
    }
    final params = <String, dynamic>{
      'p_id': ticket['id'],
      'p_action': action,
      'p_kind': account?.kind,
      'p_account_id': account?.id,
      'p_reason': reason,
    };
    await _run(() async {
      await _client.rpc('transition_restaurant_ticket', params: params);
    });
  }

  List<Map<String, dynamic>> _rows(Map<String, dynamic> data, String key) =>
      List<Map<String, dynamic>>.from(data[key] as List);

  @override
  Widget build(BuildContext context) {
    final title = Theme.of(context).textTheme.titleLarge;
    return Scaffold(
      appBar: AppBar(title: const Text('Restaurant'), actions: [
        const SessionAccountAction(),
        IconButton(
            onPressed: _pending ? null : _refresh,
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh)),
      ]),
      body: SafeArea(
        child: FutureBuilder<Map<String, dynamic>>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (!snapshot.hasData) {
              return ScreenStateView.error(
                  message: 'Le module Restaurant est indisponible.',
                  onAction: _refresh);
            }
            final data = snapshot.data!;
            final kitchens = _rows(data, 'kitchens');
            final recipes = _rows(data, 'recipes');
            final ingredients = _rows(data, 'ingredients');
            final tickets = _rows(data, 'tickets');
            return ListView(
              padding: const EdgeInsets.all(AppTheme.spaceLarge),
              children: [
                Wrap(
                  spacing: AppTheme.spaceSmall,
                  runSpacing: AppTheme.spaceSmall,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _pending ? null : _newKitchen,
                      icon: const Icon(Icons.warehouse_outlined),
                      label: const Text('Créer une cuisine'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _pending || ingredients.isEmpty
                          ? null
                          : () => _editRecipe(ingredients),
                      icon: const Icon(Icons.menu_book_outlined),
                      label: const Text('Nouvelle recette'),
                    ),
                    FilledButton.icon(
                      onPressed: _pending || kitchens.isEmpty || recipes.isEmpty
                          ? null
                          : () => _order(recipes, kitchens),
                      icon: const Icon(Icons.add),
                      label: const Text('Nouveau ticket'),
                    ),
                  ],
                ),
                if (kitchens.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: AppTheme.spaceSmall),
                    child: Text(
                        'Créez un entrepôt Cuisine, puis réceptionnez les achats qui lui sont destinés.'),
                  ),
                if (ingredients.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: AppTheme.spaceSmall),
                    child: Text(
                        'Ajoutez au catalogue les intrants et leurs unités de stock.'),
                  ),
                const SizedBox(height: AppTheme.spaceSection),
                Text('Recettes', style: title),
                for (final recipe in recipes)
                  Card(
                    margin: const EdgeInsets.only(top: AppTheme.spaceSmall),
                    child: ListTile(
                      title: Text(recipe['name'] as String),
                      subtitle: Text(
                          "Version ${recipe['version']} · ${recipe['price']} ${recipe['currency']}"),
                      trailing: IconButton(
                        tooltip: 'Modifier la recette',
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: _pending || ingredients.isEmpty
                            ? null
                            : () => _editRecipe(ingredients, recipe),
                      ),
                    ),
                  ),
                if (recipes.isEmpty)
                  const ListTile(title: Text('Aucune recette.')),
                const SizedBox(height: AppTheme.spaceSection),
                Text('Tickets récents', style: title),
                if (tickets.isEmpty)
                  const ListTile(title: Text('Aucun ticket restaurant.')),
                for (final ticket in tickets) _ticketCard(ticket),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _ticketCard(Map<String, dynamic> ticket) {
    final status = ticket['status'];
    final label = switch (status) {
      'ordered' => 'À préparer',
      'preparing' => 'En préparation',
      'prepared' => 'Prêt',
      'served' => 'Servi',
      'sold' => 'Encaissé',
      'cancelled' => 'Annulé',
      'lost' => 'Perte restaurant',
      _ => 'En cours',
    };
    final price = ticket['price'] as num;
    final quantity = ticket['quantity'] as int;
    return Card(
      margin: const EdgeInsets.only(top: AppTheme.spaceSmall),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("$quantity × ${ticket['dish']} · $label",
                style: Theme.of(context).textTheme.titleMedium),
            Text(
                "${ticket['kitchen']} · Recette v${ticket['version']} · ${(price * quantity).toStringAsFixed(2)} ${ticket['currency']}"),
            if (ticket['prepared_cost_cdf'] case final num cost)
              Text('Coût des intrants : ${cost.toStringAsFixed(2)} CDF'),
            if (ticket['loss_reason'] case final String reason) Text(reason),
            Wrap(
              spacing: AppTheme.spaceSmall,
              children: [
                if (status == 'ordered') ...[
                  FilledButton(
                    onPressed:
                        _pending ? null : () => _transition(ticket, 'prepare'),
                    child: const Text('Préparer'),
                  ),
                  TextButton(
                    onPressed:
                        _pending ? null : () => _transition(ticket, 'cancel'),
                    child: const Text('Annuler le ticket'),
                  ),
                ],
                if (status == 'preparing')
                  FilledButton(
                    onPressed:
                        _pending ? null : () => _transition(ticket, 'ready'),
                    child: const Text('Marquer prêt'),
                  ),
                if (status == 'prepared' || status == 'served')
                  FilledButton(
                    onPressed:
                        _pending ? null : () => _transition(ticket, 'sell'),
                    child: const Text('Encaisser'),
                  ),
                if (status == 'preparing' || status == 'prepared')
                  TextButton(
                    onPressed:
                        _pending ? null : () => _transition(ticket, 'lose'),
                    child: const Text('Déclarer une perte'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
