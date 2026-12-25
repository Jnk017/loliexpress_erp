import '../../widgets/cash_count_grid.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../cod_cash/cod_cash.dart';
import 'package:flutter/foundation.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/auth_service.dart';
import '../../services/role_service.dart';
import 'package:flutter/material.dart';

import '../../core/request_id.dart';
import '../../services/delivery_service.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_bottom_bar.dart';

class DeliveryTracking extends StatefulWidget {
  const DeliveryTracking({super.key});

  @override
  State<DeliveryTracking> createState() => _DeliveryTrackingState();
}

class _DeliveryTrackingState extends State<DeliveryTracking> {
  bool _canInspectReturns = false;
  bool _canDeclareSellable = false;
  String? _status;

  bool get _managesDeliveries =>
      RoleService.instance.hasPermission('deliveries.manage');

  @override
  void initState() {
    super.initState();
    _loadReturnPermission();
  }

  Future<void> _loadReturnPermission() async {
    try {
      final role = await DeliveryService.instance.getActiveRole();
      if (mounted) {
        setState(() {
          _canInspectReturns =
              const ['admin', 'warehouse_staff'].contains(role);
          _canDeclareSellable = role == 'admin';
        });
      }
    } catch (_) {
      // The action remains unavailable until permission can be checked.
    }
  }

  Future<void> _inspectReturn() async {
    var orderNumber = '';
    final lookup = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Contrôler un retour client'),
        content: TextField(
          decoration: const InputDecoration(labelText: 'Numéro de commande'),
          onChanged: (value) => orderNumber = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, orderNumber.trim()),
            child: const Text('Rechercher'),
          ),
        ],
      ),
    );
    if (!mounted || lookup == null || lookup.isEmpty) return;
    try {
      final service = DeliveryService.instance;
      final lines = await service.getReturnLines(lookup);
      if (!mounted) return;
      if (lines.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Aucun article remis et encore retournable.')),
        );
        return;
      }
      final line = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Article retourné'),
          children: [
            for (final line in lines)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, line),
                child: Text(
                    '${line['product_name']} · ${line['sku']} · ${line['remaining_quantity']} restant(s)'),
              ),
          ],
        ),
      );
      if (!mounted || line == null) return;
      final max = line['remaining_quantity'] as int;
      final requestId = newRequestId();
      var returnedText = '';
      var sellableText = _canDeclareSellable ? '' : '0';
      var note = '';
      var busy = false;
      var submitted = false;
      String? error;
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => StatefulBuilder(
          builder: (dialogContext, update) => PopScope(
            canPop: !busy,
            child: AlertDialog(
              title: const Text('Résultat du contrôle'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Dépôt : ${line['warehouse_name']}'),
                    TextField(
                      enabled: !submitted,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                          labelText: 'Quantité contrôlée'),
                      onChanged: (value) => returnedText = value,
                    ),
                    if (_canDeclareSellable)
                      TextField(
                        enabled: !submitted,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                            labelText: 'Quantité déclarée revendable'),
                        onChanged: (value) => sellableText = value,
                      )
                    else
                      const Text(
                          'Enregistrez ici uniquement un retour entièrement non revendable. Pour les unités revendables, demandez le contrôle d’un admin.'),
                    TextField(
                      enabled: !submitted,
                      decoration: const InputDecoration(
                          labelText: 'Constat du contrôle'),
                      onChanged: (value) => note = value,
                    ),
                    if (error != null) Text(error!),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Fermer'),
                ),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final returned = int.tryParse(returnedText.trim());
                          final sellable = int.tryParse(sellableText.trim());
                          if (returned == null ||
                              returned < 1 ||
                              returned > max ||
                              sellable == null ||
                              sellable < 0 ||
                              sellable > returned ||
                              note.trim().isEmpty ||
                              note.trim().length > 1000) {
                            update(() => error =
                                'Vérifiez les quantités et le constat.');
                            return;
                          }
                          update(() {
                            submitted = true;
                            busy = true;
                            error = null;
                          });
                          try {
                            await service.inspectCustomerReturn(
                              orderItemId: line['order_item_id'] as String,
                              returnedQuantity: returned,
                              sellableQuantity: sellable,
                              inspectionNote: note.trim(),
                              requestId: requestId,
                            );
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext, true);
                            }
                          } catch (_) {
                            if (dialogContext.mounted) {
                              update(() {
                                busy = false;
                                error =
                                    'Enregistrement non confirmé. Réessayez ou vérifiez le retour.';
                              });
                            }
                          }
                        },
                  child:
                      Text(submitted ? 'Réessayer' : 'Enregistrer le contrôle'),
                ),
              ],
            ),
          ),
        ),
      );
      if (mounted && saved == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Contrôle enregistré. Seules les unités revendables sont en stock.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Impossible de rechercher le retour.')),
        );
      }
    }
  }

  late Future<(List<Map<String, dynamic>>, Map<String, dynamic>)> _missions =
      _loadMissions();

  Future<(List<Map<String, dynamic>>, Map<String, dynamic>)>
      _loadMissions() async {
    final results = await Future.wait([
      DeliveryService.instance.getDeliveries(status: _status),
      DeliveryService.instance.cashTotals(),
    ]);
    return (
      results[0] as List<Map<String, dynamic>>,
      results[1] as Map<String, dynamic>
    );
  }

  Future<void> _refresh() async {
    final fresh = _loadMissions();
    setState(() => _missions = fresh);
    try {
      await fresh;
    } catch (_) {
      // The list renders the retry state.
    }
  }

  Future<void> _logout() async {
    try {
      await AuthService.instance.signOut();
      if (!mounted) return;
      RoleService.instance.setRole(null);
      Navigator.of(context)
          .pushNamedAndRemoveUntil('/login-screen', (_) => false);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Déconnexion impossible. Réessayez.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        bottomNavigationBar: const CustomBottomBar(currentIndex: 0),
        appBar: CustomAppBar(
          title: _managesDeliveries ? 'Livraisons' : 'Mes missions',
          showBackButton: Navigator.canPop(context),
          actions: [
            if (!_managesDeliveries)
              IconButton(
                tooltip: 'Ma caisse COD',
                icon: const Icon(Icons.point_of_sale_outlined),
                onPressed: () =>
                    Navigator.of(context).push<void>(MaterialPageRoute(
                  builder: (_) => const CodCash(mode: CodCashMode.driver),
                )),
              ),
            IconButton(
                onPressed: () =>
                    Navigator.of(context).pushNamed('/ai-assistant'),
                icon: const Icon(Icons.auto_awesome_outlined),
                tooltip: 'Mariel'),
            IconButton(
                onPressed: () =>
                    Navigator.of(context).pushNamed('/notifications-center'),
                icon: const Icon(Icons.notifications_outlined),
                tooltip: 'Notifications'),
            if (_canInspectReturns)
              IconButton(
                  onPressed: _inspectReturn,
                  icon: const Icon(Icons.assignment_return_outlined),
                  tooltip: 'Contrôler un retour'),
            IconButton(
                onPressed: _logout,
                icon: const Icon(Icons.logout),
                tooltip: 'Se déconnecter'),
          ],
        ),
        body: FutureBuilder<(List<Map<String, dynamic>>, Map<String, dynamic>)>(
          future: _missions,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                  child: OutlinedButton(
                      onPressed: _refresh,
                      child: const Text('Chargement impossible. Réessayer')));
            }
            final (missions, totals) = snapshot.data!;
            return RefreshIndicator(
                onRefresh: _refresh,
                child: ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(16),
                  itemCount: missions.length + (missions.isEmpty ? 2 : 1),
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_managesDeliveries) ...[
                            DropdownButtonFormField<String>(
                              initialValue: _status ?? 'all',
                              decoration: const InputDecoration(
                                  labelText: 'Statut de livraison'),
                              items: const [
                                DropdownMenuItem(
                                    value: 'all',
                                    child: Text('Tous les statuts')),
                                DropdownMenuItem(
                                    value: 'pending', child: Text('À livrer')),
                                DropdownMenuItem(
                                    value: 'in_transit',
                                    child: Text('En cours')),
                                DropdownMenuItem(
                                    value: 'delivered', child: Text('Livrées')),
                                DropdownMenuItem(
                                    value: 'failed', child: Text('En échec')),
                              ],
                              onChanged: (value) {
                                _status = value == 'all' ? null : value;
                                _refresh();
                              },
                            ),
                            if (RoleService.instance
                                .canAccess('/sales-order-processing'))
                              TextButton.icon(
                                onPressed: () => Navigator.pushNamed(
                                    context, '/sales-order-processing'),
                                icon: const Icon(Icons.local_shipping_outlined),
                                label: const Text(
                                    'Ouvrir les commandes pour planifier'),
                              ),
                          ],
                          Card(
                              child: ListTile(
                            leading: const Icon(Icons.payments_outlined),
                            title: const Text('Total cash à collecter'),
                            subtitle: Text(!totals.values.any(
                                    (amount) => amount is num && amount > 0)
                                ? 'Aucun encaissement attendu'
                                : totals.entries
                                    .map((e) => _money(e.value as num, e.key))
                                    .join(' · ')),
                          )),
                        ],
                      );
                    }
                    if (missions.isEmpty) {
                      return const ListTile(
                        leading: Icon(Icons.local_shipping_outlined),
                        title: Text('Aucune mission.'),
                        subtitle: Text(
                            'Aucune livraison pour le filtre sélectionné.'),
                      );
                    }
                    final mission = missions[index - 1];
                    final order = mission['sales_orders'] as Map;
                    final customer = order['customers'] as Map;
                    final status = switch (mission['status']) {
                      'delivered' => 'Livrée',
                      'failed' => 'Échec',
                      'in_transit' => 'En cours',
                      _ => 'À livrer',
                    };
                    return Card(
                        child: ListTile(
                      title: Text(customer['company_name'] as String? ??
                          'Client sans nom'),
                      subtitle: Text(
                          '${order['order_number']} · $status\n${mission['delivery_address'] ?? ''}'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        await Navigator.of(context).push<void>(
                            MaterialPageRoute(
                                builder: (_) =>
                                    _MissionPage(mission: mission)));
                        if (mounted) await _refresh();
                      },
                    ));
                  },
                ));
          },
        ),
      );
}

String _money(num amount, String currency) =>
    '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: 2).format(amount)} $currency';

class _MissionPage extends StatefulWidget {
  const _MissionPage({required this.mission});
  final Map<String, dynamic> mission;

  @override
  State<_MissionPage> createState() => _MissionPageState();
}

class _MissionPageState extends State<_MissionPage> {
  bool _busy = false;
  bool _delivered = false;
  bool _mapOpen = false;

  String? _meaningfulAddress(Object? value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ||
            RegExp(r'^(xyz|n/a|test|[-.]+)$', caseSensitive: false)
                .hasMatch(text)
        ? null
        : text;
  }

  String get _id => widget.mission['id'] as String;
  Map get _order => widget.mission['sales_orders'] as Map;
  num get _cash => _order['cod_amount'] as num? ?? 0;
  String get _currency => _order['currency'] as String? ?? 'CDF';

  void _feedback(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) _feedback(success);
    } on StateError catch (error) {
      if (mounted) {
        _feedback(switch (error.message) {
          'Insufficient stock in the assigned warehouse' =>
            'Stock insuffisant dans le dépôt. Contactez le magasinier.',
          'Reconcile the warehouse stock before handover' =>
            'Le stock du dépôt doit être rapproché.',
          'The order must be shipped before handover' =>
            'La commande doit être expédiée avant la remise.',
          'Pending delivery and active assigned warehouse required' =>
            'La mission doit être active et rattachée à un dépôt ouvert.',
          'Delivery confirmation denied' =>
            'Cette mission ne relève plus de votre affectation.',
          'Delivery warehouse must match order origin' =>
            'Vérifiez le dépôt de départ de la commande.',
          'Confirm the exact cash collected for this invoice' =>
            'Le solde a changé. Rouvrez la mission pour actualiser.',
          _ => 'Remise refusée. Vérifiez l’affectation et le dépôt.',
        });
      }
    } catch (_) {
      if (mounted) {
        _feedback('Opération indisponible. Vérifiez votre connexion.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _acceptCod() => _run(() async {
        await Supabase.instance.client.rpc(
          'accept_cod_delivery',
          params: {'p_delivery_id': _id},
        );
      }, 'Mission COD acceptée. La caisse est ouverte.');

  Future<void> _confirm() async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Confirmer la livraison ?'),
              content: Text(_cash > 0
                  ? 'Confirmez après remise des colis et encaissement de ${_money(_cash, _currency)}.'
                  : 'Confirmez après avoir remis les colis au client.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Annuler')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Confirmer')),
              ],
            ));
    if (!mounted || confirmed != true) return;
    final notes = _cash > 0
        ? await confirmCashDenominations(context,
            currency: _currency,
            amount: _cash,
            title: 'Billetage encaissé à la livraison')
        : null;
    if (!mounted || (_cash > 0 && notes == null)) return;
    await _run(() async {
      if (_cash > 0) {
        await Supabase.instance.client.rpc(
          'accept_cod_delivery',
          params: {'p_delivery_id': _id},
        );
      }
      await DeliveryService.instance.updateDeliveryStatus(_id, 'delivered',
          collected: _cash, cashNotes: notes);
      if (mounted) setState(() => _delivered = true);
    }, 'Livraison confirmée.');
  }

  Future<void> _report() async {
    var description = '';
    final value = await showDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('Signaler un problème'),
                  content: TextField(
                      maxLength: 1000,
                      maxLines: 3,
                      decoration: const InputDecoration(
                          labelText: 'Description', counterText: ''),
                      onChanged: (text) =>
                          update(() => description = text.trim())),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Annuler')),
                    FilledButton(
                        onPressed: description.isEmpty
                            ? null
                            : () => Navigator.pop(context, description),
                        child: const Text('Envoyer')),
                  ],
                )));
    if (!mounted || value == null) return;
    await _run(() => DeliveryService.instance.reportIssue(_id, value),
        'Signalement transmis.');
  }

  Future<void> _open(Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Some devices have no application that can open this URL.
    }
    if (mounted) _feedback('Aucune application disponible.');
  }

  @override
  Widget build(BuildContext context) {
    final mission = widget.mission;
    final customer = _order['customers'] as Map;
    final phone = customer['phone'] as String? ?? '';
    final address = _meaningfulAddress(mission['delivery_address']);
    final customerAddress = _meaningfulAddress(mission['customer_address']);
    final paymentDocument = _order['payment_document'] as String?;
    final latitude = mission['latitude'];
    final longitude = mission['longitude'];
    final coordinates = latitude is num &&
            longitude is num &&
            (latitude != 0 || longitude != 0) &&
            latitude.abs() <= 90 &&
            longitude.abs() <= 180
        ? LatLng(latitude.toDouble(), longitude.toDouble())
        : null;
    final destination = coordinates == null
        ? address ?? customerAddress
        : '${coordinates.latitude},${coordinates.longitude}';
    final showMap = !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        const bool.fromEnvironment('DELIVERY_IN_APP_MAP');
    final showActions = !_delivered &&
        const ['pending', 'in_transit'].contains(mission['status']);
    return Scaffold(
      appBar: AppBar(title: Text('Mission ${_order['order_number']}')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(customer['company_name'] as String? ?? 'Client sans nom',
            style: Theme.of(context).textTheme.titleLarge),
        if (phone.isNotEmpty)
          ListTile(
              leading: const Icon(Icons.call_outlined),
              title: Text(phone),
              onTap: () => _open(Uri(scheme: 'tel', path: phone))),
        ListTile(
          leading: const Icon(Icons.location_on_outlined),
          title: const Text('Adresse du client'),
          subtitle: Text(customerAddress ?? 'Non renseignée'),
        ),
        if (address != null && address != customerAddress)
          ListTile(
              title: const Text('Adresse de livraison'),
              subtitle: Text(address)),
        if (mission['origin_name'] case final String origin)
          ListTile(
              leading: const Icon(Icons.warehouse_outlined),
              title: const Text('Dépôt de départ'),
              subtitle: Text(origin)),
        if (showMap && coordinates != null)
          TextButton.icon(
            onPressed: () => setState(() => _mapOpen = !_mapOpen),
            icon: const Icon(Icons.map_outlined),
            label: Text(
                _mapOpen ? 'Masquer la carte' : 'Afficher la carte intégrée'),
          ),
        if (_mapOpen && showMap && coordinates != null)
          SizedBox(
            height: 220,
            child: GoogleMap(
              initialCameraPosition:
                  CameraPosition(target: coordinates, zoom: 15),
              markers: {
                Marker(
                    markerId: const MarkerId('destination'),
                    position: coordinates),
              },
              myLocationButtonEnabled: false,
            ),
          ),
        if (destination != null)
          OutlinedButton.icon(
              icon: const Icon(Icons.map_outlined),
              label: const Text('Ouvrir l’itinéraire'),
              onPressed: () => _open(Uri.https('www.google.com', '/maps/dir/',
                  {'api': '1', 'destination': destination}))),
        ListTile(
            title: const Text('Montant à encaisser'),
            trailing: Text(!showActions
                ? 'Mission terminée'
                : paymentDocument == 'missing'
                    ? 'Facture non émise'
                    : _cash <= 0
                        ? 'Aucun encaissement'
                        : _money(_cash, _currency))),
        const ListTile(title: Text('Colis et articles')),
        for (final item in mission['items'] as List? ?? const [])
          ListTile(
              title: Text(item['name'] as String? ?? 'Article'),
              trailing: Text('${item['quantity']} ${item['unit'] ?? ''}')),
      ]),
      bottomNavigationBar: showActions
          ? SafeArea(
              minimum: const EdgeInsets.all(16),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_cash > 0)
                      OutlinedButton(
                        onPressed: _busy ? null : _acceptCod,
                        child: const Text('Accepter la mission COD'),
                      ),
                    FilledButton(
                        onPressed: _busy ? null : _confirm,
                        child: const Text('Confirmer la livraison')),
                    TextButton(
                        onPressed: _busy ? null : _report,
                        child: const Text('Signaler un problème')),
                  ]),
            )
          : null,
    );
  }
}
