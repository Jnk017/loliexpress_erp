import '../stock_sessions/inter_site_stock_requests.dart';
import '../stock_sessions/stock_sessions.dart';
import '../../models/stock_packaging.dart';
import 'package:flutter/services.dart';
import '../../theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:sizer/sizer.dart';

import '../purchases/purchases_screen.dart';
import '../../services/inventory_service.dart';
import '../../services/role_service.dart';
import '../../widgets/create_reference_form.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_bottom_bar.dart';
import '../../widgets/custom_icon_widget.dart';
import './widgets/location_selector_widget.dart';
import './widgets/stock_opening_cost_dialog.dart';
import './widgets/movements_view_widget.dart';
import './widgets/stock_overview_widget.dart';

class InventoryManagement extends StatefulWidget {
  const InventoryManagement({super.key});

  @override
  State<InventoryManagement> createState() => _InventoryManagementState();
}

class _InventoryManagementState extends State<InventoryManagement>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  static const _allWarehouses = '';
  String _warehouseId = _allWarehouses;
  bool _operationPending = false;
  int _stockRevision = 0;

  Future<void> _openStockSessions() async {
    final site = _warehouseId;
    if (site.isEmpty) {
      _stockMessage('Sélectionnez un entrepôt.');
      return;
    }
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => StockSessions(site: site),
    ));
    if (mounted) {
      setState(() {
        _stockRevision++;
      });
    }
  }

  final _inventory = InventoryService.instance;
  Map<String, String> _locations = {_allWarehouses: 'Tous les entrepôts'};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadWarehouses();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadWarehouses() async {
    try {
      final rows = await _inventory.getAccessibleWarehouses();

      if (!mounted) return;
      setState(() {
        _locations = {
          if (rows.length != 1) _allWarehouses: 'Tous les entrepôts',
          for (final row in rows) row['id'] as String: row['name'] as String,
        };
        if (!_locations.containsKey(_warehouseId)) {
          _warehouseId =
              rows.length == 1 ? rows.single['id'] as String : _allWarehouses;
        }
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Impossible de charger les entrepôts.')),
      );
    }
  }

  Future<void> _showStockOperation({required bool transfer}) async {
    if (_operationPending) return;
    setState(() => _operationPending = true);
    try {
      await _loadWarehouses();
      if (!mounted) return;
      final sourceCount = _locations.keys.where((id) => id.isNotEmpty).length;
      if (sourceCount == 0) {
        _stockMessage('Créez ou activez un entrepôt avant de gérer le stock.');
        return;
      }
      final destinations = transfer
          ? await _inventory.getStockTransferDestinations()
          : const <String, String>{};
      if (!mounted) return;
      if (transfer && destinations.length < 2) {
        _stockMessage('Le transfert nécessite deux entrepôts actifs.');
        return;
      }
      final rows = await _inventory.getStock();
      if (!mounted) return;
      final eligible = rows
          .where((row) =>
              row['product_id'] is String &&
              _locations.containsKey(row['warehouse_id']) &&
              (!transfer || (row['quantity'] as num) > 0))
          .toList();
      if (eligible.isEmpty) {
        _stockMessage(transfer
            ? 'Aucun produit en stock dans cet entrepôt. Sélectionnez un autre entrepôt source ou réceptionnez d’abord du stock.'
            : 'Aucune ligne de stock à compter. Réceptionnez d’abord les marchandises.');
        return;
      }
      Map<String, dynamic>? selected;
      String? source = _warehouseId.isEmpty ? null : _warehouseId;
      String? destination;
      if (source == null && sourceCount == 1) {
        source = _locations.keys.firstWhere((id) => id.isNotEmpty);
      }
      String? unit;
      var quantityText = '';
      var reasonText = '';
      String? countReason;
      String? responsibleId;
      final peopleBySite = <String, Future<List<Map<String, dynamic>>>>{};
      String? error;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (_, updateDialog) {
            final packaging =
                StockPackaging.fromProduct(selected?['products'] as Map?);
            final stock = (selected?['quantity'] as num?)?.toInt();
            final baseQuantity =
                packaging.toBase(int.tryParse(quantityText.trim()), unit);
            return AlertDialog(
              title:
                  Text(transfer ? 'Transfert de stock' : 'Inventaire physique'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    spacing: 12,
                    children: [
                      DropdownButtonFormField<String>(
                        initialValue: source,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText:
                              transfer ? 'Entrepôt de provenance' : 'Entrepôt',
                        ),
                        items: [
                          for (final entry in _locations.entries)
                            if (entry.key.isNotEmpty)
                              DropdownMenuItem(
                                  value: entry.key, child: Text(entry.value)),
                        ],
                        onChanged: sourceCount == 1
                            ? null
                            : (value) => updateDialog(() {
                                  source = value;
                                  responsibleId = null;
                                  selected = null;
                                  unit = null;
                                  quantityText = '';
                                  error = null;
                                  if (destination == source) destination = null;
                                }),
                      ),
                      if (transfer)
                        DropdownButtonFormField<String>(
                          key: ValueKey(('destination', source)),
                          initialValue: destination,
                          isExpanded: true,
                          decoration: const InputDecoration(
                              labelText: 'Entrepôt de destination'),
                          items: [
                            for (final entry in destinations.entries)
                              if (entry.key != source)
                                DropdownMenuItem(
                                    value: entry.key, child: Text(entry.value)),
                          ],
                          onChanged: (value) =>
                              updateDialog(() => destination = value),
                        ),
                      if (transfer &&
                          source != null &&
                          !eligible.any((row) => row['warehouse_id'] == source))
                        const Text(
                          'Aucun produit en stock dans cet entrepôt. '
                          'Sélectionnez un autre entrepôt source ou réceptionnez '
                          'd’abord du stock.',
                        ),
                      DropdownMenu<Map<String, dynamic>>(
                        key: ValueKey(('product', source)),
                        expandedInsets: EdgeInsets.zero,
                        enableFilter: true,
                        requestFocusOnTap: true,
                        enabled: source != null &&
                            (!transfer ||
                                eligible.any(
                                    (row) => row['warehouse_id'] == source)),
                        label: const Text('Rechercher un produit'),
                        dropdownMenuEntries: [
                          for (final row in eligible)
                            if (row['warehouse_id'] == source)
                              DropdownMenuEntry(
                                  value: row,
                                  label: [
                                    (row['products'] as Map?)?['name'] ??
                                        'Produit',
                                    (row['products'] as Map?)?['sku'],
                                  ].whereType<String>().join(' · ')),
                        ],
                        onSelected: (value) => updateDialog(() {
                          if (identical(selected, value)) return;
                          selected = value;
                          unit = value == null
                              ? null
                              : StockPackaging.fromProduct(
                                      value['products'] as Map?)
                                  .baseUnit;
                          quantityText = '';
                          error = null;
                        }),
                      ),
                      if (stock != null) ...[
                        Text(
                            '${transfer ? 'Stock disponible' : 'Stock théorique'} : ${packaging.format(stock)}'),
                        DropdownButtonFormField<String>(
                          key: ValueKey(
                              ('unit', source, selected?['product_id'])),
                          initialValue: unit,
                          isExpanded: true,
                          decoration: const InputDecoration(
                              labelText: 'Conditionnement'),
                          items: [
                            for (final entry in packaging.units.entries)
                              DropdownMenuItem(
                                  value: entry.key,
                                  child: Text(
                                    entry.value == 1
                                        ? entry.key
                                        : '${entry.key} · ${packaging.formatBase(entry.value)}',
                                  )),
                          ],
                          onChanged: (value) =>
                              updateDialog(() => unit = value),
                        ),
                        TextField(
                          key: ValueKey(
                              ('quantity', source, selected?['product_id'])),
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly
                          ],
                          decoration: InputDecoration(
                            labelText: transfer
                                ? 'Quantité à transférer'
                                : 'Quantité comptée',
                          ),
                          onChanged: (value) =>
                              updateDialog(() => quantityText = value),
                        ),
                        if (baseQuantity != null)
                          Text(transfer
                              ? 'Équivalent : ${packaging.formatBase(baseQuantity)}'
                              : 'Écart : ${baseQuantity > stock ? '+' : ''}${packaging.formatBase(baseQuantity - stock)}'),
                      ],
                      if (!transfer &&
                          baseQuantity != null &&
                          baseQuantity != stock)
                        DropdownButtonFormField<String>(
                          initialValue: countReason,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Motif'),
                          items: const [
                            'Casse',
                            'Vol',
                            'Péremption',
                            'Erreur de saisie',
                            'Autre'
                          ]
                              .map((reason) => DropdownMenuItem(
                                  value: reason, child: Text(reason)))
                              .toList(),
                          onChanged: (value) =>
                              updateDialog(() => countReason = value),
                        ),
                      if (!transfer &&
                          source != null &&
                          baseQuantity != null &&
                          baseQuantity != stock)
                        FutureBuilder<List<Map<String, dynamic>>>(
                          future: peopleBySite.putIfAbsent(
                              source!,
                              () => _inventory
                                  .listStockCountResponsibles(source!)),
                          builder: (context, snapshot) {
                            if (snapshot.hasError) {
                              return const Text(
                                  'Responsables du site indisponibles.');
                            }
                            if (!snapshot.hasData) {
                              return const LinearProgressIndicator();
                            }
                            final people = snapshot.data!;
                            if (people.isEmpty) {
                              return const Text(
                                  'Aucun responsable actif rattaché à cet entrepôt.');
                            }
                            return DropdownButtonFormField<String>(
                              key: ValueKey(('responsible', source)),
                              initialValue:
                                  people.any((p) => p['id'] == responsibleId)
                                      ? responsibleId
                                      : null,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                  labelText: 'Responsable'),
                              items: [
                                for (final p in people)
                                  DropdownMenuItem(
                                      value: p['id'] as String,
                                      child: Text(p['full_name'] as String)),
                              ],
                              onChanged: (value) =>
                                  updateDialog(() => responsibleId = value),
                            );
                          },
                        ),
                      if (transfer || countReason == 'Autre')
                        TextField(
                          maxLength: 160,
                          decoration: InputDecoration(
                              labelText: transfer
                                  ? 'Motif du transfert'
                                  : 'Préciser le motif',
                              counterText: ''),
                          onChanged: (value) => reasonText = value,
                        ),
                      if (error != null)
                        Text(error!,
                            style: TextStyle(
                                color:
                                    Theme.of(dialogContext).colorScheme.error)),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Annuler'),
                ),
                FilledButton(
                  onPressed: () {
                    if (stock == null ||
                        baseQuantity == null ||
                        (transfer &&
                            (destination == null ||
                                baseQuantity == 0 ||
                                baseQuantity > stock)) ||
                        (transfer && reasonText.trim().isEmpty) ||
                        (!transfer &&
                            baseQuantity != stock &&
                            (responsibleId == null ||
                                countReason == null ||
                                (countReason == 'Autre' &&
                                    reasonText.trim().isEmpty)))) {
                      updateDialog(() => error =
                          'Vérifiez les entrepôts, le produit, la quantité et le motif.');
                      return;
                    }
                    Navigator.pop(dialogContext, true);
                  },
                  child: const Text('Enregistrer'),
                ),
              ],
            );
          },
        ),
      );
      if (confirmed != true || !mounted) return;
      final sourceOpen = source != null && await StockSessions.isOpen(source!);
      if (!mounted) return;
      if (!sourceOpen) {
        _stockMessage(
            'Une ouverture de stock approuvée est nécessaire sur le site source.');
        return;
      }
      final stock = selected!;
      final quantity = int.parse(quantityText.trim());
      final reason = transfer
          ? reasonText.trim()
          : countReason == 'Autre'
              ? 'Autre : ${reasonText.trim()}'
              : countReason ?? 'Comptage conforme';
      if (transfer) {
        await _inventory.transferStock(
          productId: stock['product_id'] as String,
          sourceId: stock['warehouse_id'] as String,
          destinationId: destination!,
          quantity: quantity,
          unit: unit,
          reason: reason,
        );
      } else {
        await _inventory.recordPhysicalCount(
          productId: stock['product_id'] as String,
          warehouseId: stock['warehouse_id'] as String,
          expectedQuantity: (stock['quantity'] as num).toInt(),
          countedQuantity: StockPackaging.fromProduct(stock['products'] as Map?)
              .toBase(quantity, unit)!,
          reason: reason,
          responsibleId: responsibleId,
        );
      }
      if (!mounted) return;
      setState(() => _stockRevision++);
      _stockMessage(
          transfer ? 'Transfert enregistré.' : 'Comptage enregistré.');
    } catch (_) {
      if (mounted) {
        _stockMessage(
            'Opération non confirmée. Actualisez le stock avant de réessayer.');
      }
    } finally {
      if (mounted) setState(() => _operationPending = false);
    }
  }

  void _stockMessage(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _openReceipts() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
          builder: (_) => const PurchasesScreen(receiptsOnly: true)),
    );
    if (!mounted) return;
    await _loadWarehouses();
    if (mounted) setState(() => _stockRevision++);
  }

  Future<void> _createWarehouse() async {
    final created = await showCreateReferenceForm(
      context,
      title: 'Nouvel entrepôt',
      save: (name, address) =>
          _inventory.createWarehouse(name: name, address: address),
    );
    if (created && mounted) await _loadWarehouses();
  }

  Future<void> _openStockValuation() async {
    if (_operationPending) return;
    setState(() => _operationPending = true);
    try {
      final candidates = await _inventory.getOpeningCostCandidates(
        warehouseId: _warehouseId.isEmpty ? null : _warehouseId,
      );
      if (!mounted) return;
      if (candidates.isEmpty) {
        _stockMessage('Aucun stock sans coût dans la sélection.');
        return;
      }
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => StockOpeningCostDialog(candidates: candidates),
      );
      if (mounted && saved == true) {
        setState(() => _stockRevision++);
        _stockMessage('Coût d’ouverture enregistré.');
      }
    } catch (_) {
      if (mounted) {
        _stockMessage('Impossible de charger les stocks à valoriser.');
      }
    } finally {
      if (mounted) setState(() => _operationPending = false);
    }
  }

  Future<void> _showQuickActions() async {
    final site = _warehouseId;
    final canOperate = site.isNotEmpty && await StockSessions.isOpen(site);
    if (!mounted || site != _warehouseId) return;
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: theme.colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.all(4.w),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 12.w,
                  height: 0.5.h,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurfaceVariant
                        .withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                SizedBox(height: 2.h),
                Text(
                  'Actions Rapides',
                  style: theme.textTheme.titleLarge,
                ),
                if (!canOperate)
                  ListTile(
                    title: Text(site.isEmpty
                        ? 'Sélectionnez un entrepôt pour continuer.'
                        : 'Stock fermé ou en attente d’approbation'),
                    trailing: site.isEmpty
                        ? null
                        : TextButton(
                            onPressed: () async {
                              Navigator.pop(context);
                              await _openStockSessions();
                            },
                            child: const Text('Voir la session'),
                          ),
                  ),
                SizedBox(height: 3.h),
                if (RoleService.instance.hasPermission('purchases.receive'))
                  _buildQuickActionItem(
                    icon: 'inventory',
                    label: 'Recevoir des marchandises',
                    onTap: !canOperate
                        ? null
                        : () {
                            Navigator.pop(context);
                            _openReceipts();
                          },
                  ),
                if (RoleService.instance.currentRole == UserRole.admin)
                  _buildQuickActionItem(
                    icon: 'location_on',
                    label: 'Créer un entrepôt',
                    onTap: () {
                      Navigator.pop(context);
                      _createWarehouse();
                    },
                  ),
                if (RoleService.instance.currentRole == UserRole.admin)
                  _buildQuickActionItem(
                    icon: 'payments_outlined',
                    label: 'Coût d’ouverture du stock',
                    onTap: () {
                      Navigator.pop(context);
                      _openStockValuation();
                    },
                  ),
                if (RoleService.instance.hasPermission('stock.manage'))
                  _buildQuickActionItem(
                    icon: 'swap_horiz',
                    label: 'Transfert de Stock',
                    onTap: !canOperate
                        ? null
                        : () {
                            Navigator.pop(context);
                            _showStockOperation(transfer: true);
                          },
                  ),
                if (RoleService.instance.hasPermission('stock.manage'))
                  _buildQuickActionItem(
                    icon: 'fact_check',
                    label: 'Inventaire Physique',
                    onTap: !canOperate
                        ? null
                        : () {
                            Navigator.pop(context);
                            _showStockOperation(transfer: false);
                          },
                  ),
                SizedBox(height: 2.h),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickActionItem({
    required String icon,
    required String label,
    VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: AppTheme.loliexpressRed.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: CustomIconWidget(
                      iconName: icon,
                      color: theme.brightness == Brightness.dark
                          ? Colors.white
                          : AppTheme.loliexpressRed,
                      size: 24,
                    ),
                  ),
                ),
                SizedBox(width: 4.w),
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                CustomIconWidget(
                  iconName: 'chevron_right',
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final navigator = Navigator.of(context);
    final canPop = navigator.canPop();
    final home = RoleService.instance.getHomeRoute();
    final canReturnHome =
        home != '/inventory-management' && home != '/login-screen';

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: CustomAppBar(
        title: 'Gestion des Stocks',
        root: !canPop && !canReturnHome,
        showBackButton: canPop || canReturnHome,
        onBackPressed: !canPop && canReturnHome
            ? () => navigator.pushReplacementNamed(home)
            : null,
        variant: CustomAppBarVariant.standard,
        actions: [
          if (RoleService.instance.hasPermission('stock.manage') ||
              RoleService.instance.hasPermission('reports.site'))
            IconButton(
              tooltip: 'Transferts inter-sites de stock',
              icon: const Icon(Icons.swap_horiz),
              onPressed: () => navigator.push<void>(
                MaterialPageRoute(
                    builder: (_) => const InterSiteStockRequests()),
              ),
            ),
          if (RoleService.instance.hasPermission('stock.manage'))
            IconButton(
              tooltip: 'Sessions de stock',
              onPressed: _openStockSessions,
              icon: const Icon(Icons.fact_check_outlined),
            ),
        ],
      ),
      body: Column(
        children: [
          // Location Selector
          LocationSelectorWidget(
            selectedLocation: _warehouseId,
            locations: _locations,
            onLocationChanged: (location) {
              setState(() {
                _warehouseId = location;
              });
            },
          ),

          if (RoleService.instance.currentRole == UserRole.warehouseStaff)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                  'Dépôts et cuisines selon vos affectations. Si une cuisine manque, demandez son rattachement à un administrateur.',
                  style: theme.textTheme.bodySmall),
            ),

          // Segmented Control (Tab Bar)
          Container(
            margin: EdgeInsets.symmetric(horizontal: 4.w, vertical: 1.h),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.outline.withValues(alpha: 0.2),
              ),
            ),
            child: TabBar(
              controller: _tabController,
              indicator: BoxDecoration(
                color: AppTheme.loliexpressRed,
                borderRadius: BorderRadius.circular(10),
              ),
              labelColor: AppTheme.loliexpressWhite,
              unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
              labelStyle: theme.textTheme.labelLarge,
              unselectedLabelStyle: theme.textTheme.labelLarge,
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: Colors.transparent,
              tabs: const [
                Tab(text: 'Aperçu'),
                Tab(text: 'Mouvements'),
                Tab(text: 'Alertes'),
              ],
            ),
          ),

          // Tab Views
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                StockOverviewWidget(
                  key: ValueKey(('stock', _warehouseId, _stockRevision)),
                  warehouseId: _warehouseId.isEmpty ? null : _warehouseId,
                ),
                MovementsViewWidget(
                  key: ValueKey(('movements', _warehouseId, _stockRevision)),
                  warehouseId: _warehouseId.isEmpty ? null : _warehouseId,
                ),
                StockOverviewWidget(
                  key: ValueKey(('alerts', _warehouseId, _stockRevision)),
                  warehouseId: _warehouseId.isEmpty ? null : _warehouseId,
                  alertsOnly: true,
                ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton:
          !RoleService.instance.hasPermission('stock.manage') &&
                  !RoleService.instance.hasPermission('purchases.receive')
              ? null
              : FloatingActionButton.extended(
                  onPressed: _operationPending ? null : _showQuickActions,
                  icon: const Icon(Icons.add),
                  label: const Text('Actions'),
                  backgroundColor: AppTheme.loliexpressRed,
                ),
      bottomNavigationBar: const CustomBottomBar(currentIndex: 1),
    );
  }
}
