import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

import '../../widgets/screen_state_view.dart';
import '../../models/report_format.dart';
import '../../widgets/cash_count_grid.dart';
import 'package:flutter/services.dart';

import '../../services/company_settings_service.dart';
import '../../services/customer_service.dart';
import '../../services/delivery_service.dart';
import '../../services/order_service.dart';
import '../../services/product_service.dart';
import '../../services/role_service.dart';
import '../../widgets/custom_app_bar.dart';
import '../customer_management/customer_form.dart';
import '../../services/order_print_service.dart';
import './widgets/order_items_list.dart';
import './widgets/order_summary_card.dart';
import './widgets/product_selection_section.dart';

/// Sales Order Processing Screen
/// Streamlines mobile order creation and management for sales representatives
class SalesOrderProcessing extends StatefulWidget {
  const SalesOrderProcessing({super.key, this.quickCreateCustomer = false});

  final bool quickCreateCustomer;

  @override
  State<SalesOrderProcessing> createState() => _SalesOrderProcessingState();
}

class _SalesOrderProcessingState extends State<SalesOrderProcessing> {
  int _step = 0;
  String _customerQuery = '';
  String _discountInput = '';
  bool _repricing = false;
  bool _isProcessing = false;
  bool _isLoadingData = true;
  String? _loadError;
  bool _quickCreateOpened = false;

  int _cartPulse = 0;
  final List<Map<String, dynamic>> _orderItems = [];

  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _products = [];
  Map<String, dynamic>? _selectedCustomer;

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  Future<void> _loadInitialData() async {
    setState(() {
      _isLoadingData = true;
      _loadError = null;
    });

    try {
      final (customers, products, currency) = await (
        CustomerService.instance.getCustomerDirectory(),
        _loadCatalogue(),
        const CompanySettingsService().loadOrderCurrency(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _customers = customers.map(_mapCustomerForUi).toList();
        _products = products.map(_mapProductForUi).toList();
        if (_orderItems.isEmpty && _selectedCustomer == null) {
          _orderCurrency = currency;
        }
        _isLoadingData = false;
      });
      if (widget.quickCreateCustomer &&
          _canCreateCustomer &&
          !_quickCreateOpened) {
        _quickCreateOpened = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _createCustomer();
        });
      }
    } catch (error) {
      if (kDebugMode) debugPrint('Chargement nouvelle commande : $error');
      if (!mounted) return;
      setState(() {
        _loadError = 'Impossible de charger les données de la commande.';
        _isLoadingData = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _loadCatalogue() async {
    const pageSize = 100;
    final includeStock = RoleService.instance.hasPermission('stock.read');
    final products = <Map<String, dynamic>>[];
    while (true) {
      final page = await ProductService.instance.getProducts(
        activeOnly: true,
        includeStock: includeStock,
        limit: pageSize,
        offset: products.length,
      );
      products.addAll(page);
      if (page.length < pageSize) return products;
    }
  }

  Map<String, dynamic> _mapCustomerForUi(Map<String, dynamic> raw) {
    final creditLimit = (raw['credit_limit'] as num?)?.toDouble() ?? 0;
    String tier = 'Standard';
    if (creditLimit >= 5000000) {
      tier = 'Premium';
    } else if (creditLimit >= 2000000) {
      tier = 'Gold';
    } else if (creditLimit >= 500000) {
      tier = 'Silver';
    }

    return {
      'id': raw['id'] as String,
      'warehouseId': raw['warehouse_id'],
      'name': raw['company_name'] ?? '',
      'phone': raw['phone'] ?? '',
      'email': raw['email'] ?? '',
      'address': '${raw['address'] ?? ''}, ${raw['city'] ?? ''}'
          .trim()
          .replaceAll(RegExp(r'^,\s*|,\s*$'), ''),
      'tier': tier,
      'paymentTerms': 'Net 30 jours',
      'creditLimit': _formatNumber(creditLimit.toInt()),
    };
  }

  Map<String, dynamic> _mapProductForUi(Map<String, dynamic> raw) {
    final unitPrice = (raw['unit_price'] as num?)?.toDouble() ?? 0;
    final stockBySite = ProductService.stockByWarehouse(raw);
    final stockUnit = raw['unit_of_measure'] as String? ?? 'pièce';
    final packaging = raw['inventory_packaging'] as Map?;
    final packages = packaging?['base_unit'] == stockUnit
        ? (packaging?['packages'] as Map?)
        : null;
    final saleUnits = <String, int>{
      stockUnit: 1,
      if (packages != null)
        for (final entry in packages.entries)
          entry.key as String: (entry.value as num).toInt(),
    };
    return {
      'id': raw['id'] as String,
      'code': raw['sku'] ?? '',
      'name': raw['name'] ?? '',
      'price': unitPrice,
      'currency': raw['currency'] ?? 'CDF',
      'stockBySite': stockBySite,
      'stockUnit': stockUnit,
      'saleUnits': saleUnits,
      'image': raw['image_url'] ?? '',
      'semanticLabel': raw['name'] ?? 'Product image',
    };
  }

  String _formatNumber(int number) {
    final str = number.toString();
    final buffer = StringBuffer();
    for (int i = 0; i < str.length; i++) {
      if (i > 0 && (str.length - i) % 3 == 0) {
        buffer.write(' ');
      }
      buffer.write(str[i]);
    }
    return buffer.toString();
  }

  int? _stockAtCustomerSite(
      Map<String, dynamic> product, Map<String, dynamic>? customer) {
    final warehouseId = customer?['warehouseId'];
    final stock = product['stockBySite'] as Map<String, int>?;
    return warehouseId is String && stock != null
        ? stock[warehouseId] ?? 0
        : null;
  }

  Future<void> _handleProductAdd(Map<String, dynamic> product) async {
    final customerId = _selectedCustomer?['id'] as String?;
    if (customerId == null || _isProcessing || _repricing) return;
    final stock = _stockAtCustomerSite(product, _selectedCustomer);

    if (stock != null && stock < 1) {
      _showStockAlert(product['name'] as String, 0);
      return;
    }

    final double unitPrice;
    final currency = _orderCurrency;
    try {
      unitPrice = await OrderService.instance.getOrderUnitPrice(
        customerId: customerId,
        productId: product['id'] as String,
        unit: product['stockUnit'] as String,
        currency: currency,
      );
    } catch (_) {
      if (!mounted || _selectedCustomer?['id'] != customerId) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tarif client indisponible. Réessayez.')),
      );
      return;
    }
    if (!mounted ||
        _selectedCustomer?['id'] != customerId ||
        _orderCurrency != currency ||
        _isProcessing ||
        _repricing ||
        _step != 1) {
      return;
    }

    final existingIndex = _orderItems.indexWhere(
      (item) =>
          item['productId'] == product['id'] &&
          item['saleUnit'] == product['stockUnit'],
    );
    final existingItem = existingIndex < 0 ? null : _orderItems[existingIndex];
    final nextQuantity = (existingItem?['quantity'] as int? ?? 0) + 1;
    if (!_quantityFits(nextQuantity, 1, stock, product['id'],
        replacing: existingItem)) {
      _showStockAlert(product['name'] as String, stock ?? 100000);
      return;
    }
    setState(() {
      if (existingIndex >= 0) {
        final currentQty = _orderItems[existingIndex]['quantity'] as int;
        _orderItems[existingIndex]['quantity'] = currentQty + 1;
        _cartPulse++;
      } else {
        _orderItems.add({
          'productId': product['id'],
          'name': product['name'],
          'code': product['code'],
          'unitPrice': unitPrice,
          'quantity': 1,
          'image': product['image'],
          'semanticLabel': product['semanticLabel'],
          'maxStock': stock,
          'stockUnit': product['stockUnit'],
          'saleUnits': product['saleUnits'],
          'saleUnit': product['stockUnit'],
          'saleFactor': 1,
        });
        _cartPulse++;
      }
    });

    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('Produit ajouté au panier.'),
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(16, 0, 16, 76),
        duration: Duration(milliseconds: 900),
      ));
  }

  bool _quantityFits(int quantity, int factor, int? stock, Object? productId,
      {Map<String, dynamic>? replacing}) {
    final baseQuantity = quantity * factor;
    if (quantity < 1 || baseQuantity > 100000) return false;
    if (stock == null) return true;
    final otherLines = _orderItems.where((line) =>
        !identical(line, replacing) && line['productId'] == productId);
    final otherQuantity = otherLines.fold<int>(
        0,
        (sum, line) =>
            sum + (line['quantity'] as int) * (line['saleFactor'] as int));
    return baseQuantity + otherQuantity <= stock;
  }

  Future<void> _handleSaleUnitChange(int index, String unit) async {
    if (_repricing || _isProcessing) return;
    final customer = _selectedCustomer?['id'] as String?;
    if (customer == null) return;
    final item = _orderItems[index];
    final factor = (item['saleUnits'] as Map<String, int>)[unit]!;
    final stock = item['maxStock'] as int?;
    if (!_quantityFits(
        item['quantity'] as int, factor, stock, item['productId'],
        replacing: item)) {
      _showStockAlert(item['name'] as String, stock ?? 100000);
      return;
    }
    setState(() => _repricing = true);
    try {
      final price = await OrderService.instance.getOrderUnitPrice(
        customerId: customer,
        productId: item['productId'] as String,
        unit: unit,
        currency: _orderCurrency,
      );
      if (!mounted || !_orderItems.contains(item)) return;
      if (!_quantityFits(
          item['quantity'] as int, factor, stock, item['productId'],
          replacing: item)) {
        return;
      }
      setState(() {
        item['saleUnit'] = unit;
        item['saleFactor'] = factor;
        item['unitPrice'] = price;
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Tarif du conditionnement indisponible.')),
        );
      }
    } finally {
      if (mounted) setState(() => _repricing = false);
    }
  }

  void _handleQuantityChange(int index, int newQuantity) {
    final item = _orderItems[index];
    final stock = item['maxStock'] as int?;
    if (!_quantityFits(
        newQuantity, item['saleFactor'] as int, stock, item['productId'],
        replacing: item)) {
      _showStockAlert(item['name'] as String, stock ?? 100000);
      return;
    }
    setState(() => item['quantity'] = newQuantity);
  }

  void _handleRemoveItem(int index) {
    setState(() {
      _orderItems.removeAt(index);
    });
    HapticFeedback.mediumImpact();
  }

  void _handleEditItem(int index) {
    final item = _orderItems[index];
    final stock = item['maxStock'] as int?;
    final factor = item['saleFactor'] as int;
    _showQuantityDialog(index, item['quantity'] as int,
        (stock == null || stock > 100000 ? 100000 : stock) ~/ factor);
  }

  void _showQuantityDialog(int index, int currentQty, int? maxStock) {
    final theme = Theme.of(context);
    final controller = TextEditingController(text: currentQty.toString());

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          'Modifier la quantité',
          style: theme.textTheme.titleMedium,
        ),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: 'Quantité',
            hintText: maxStock == null ? null : 'Max: $maxStock',
            border: const OutlineInputBorder(),
          ),
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Annuler',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              final newQty = int.tryParse(controller.text) ?? currentQty;
              if (newQty > 0 && (maxStock == null || newQty <= maxStock)) {
                _handleQuantityChange(index, newQty);
                Navigator.pop(context);
              } else if (maxStock != null) {
                _showStockAlert(_orderItems[index]['name'] as String, maxStock);
              }
            },
            child: const Text('Confirmer'),
          ),
        ],
      ),
    );
  }

  void _showStockAlert(String productName, int availableStock) {
    final theme = Theme.of(context);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          availableStock > 0
              ? 'Stock insuffisant pour $productName. Disponible: $availableStock'
              : '$productName est en rupture de stock',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onError,
          ),
        ),
        backgroundColor: theme.colorScheme.error,
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'OK',
          textColor: theme.colorScheme.onError,
          onPressed: () {},
        ),
      ),
    );

    HapticFeedback.heavyImpact();
  }

  String _orderCurrency = 'CDF';

  double _calculateSubtotal() {
    return _orderItems.fold(0.0, (sum, item) {
      final quantity = item['quantity'] as int;
      final unitPrice = item['unitPrice'] as double;
      return sum + (quantity * unitPrice * 100).round() / 100;
    });
  }

  double? _parseDiscount() {
    if (!RoleService.instance.hasPermission('orders.discount') ||
        _discountInput.trim().isEmpty) {
      return 0;
    }
    final input = _discountInput.trim().replaceAll(',', '.');
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(input)) return null;
    final amount = double.tryParse(input);
    return amount != null && amount.isFinite && amount <= _calculateSubtotal()
        ? amount
        : null;
  }

  double _calculateDiscount() => _parseDiscount() ?? 0;

  double _calculateTax() {
    // create_order_with_items currently stores tax_amount = 0. Keep the preview
    // aligned with the persisted total until a server-side tax rule exists.
    return 0;
  }

  double _calculateTotal() {
    final subtotal = _calculateSubtotal();
    final discount = _calculateDiscount();
    final tax = _calculateTax();
    return subtotal - discount + tax;
  }

  static const _orderNextStatus = {
    'pending': ('confirmed', 'Confirmer'),
    'confirmed': ('processing', 'Mettre en préparation'),
    'processing': ('shipped', 'Marquer expédiée'),
  };

  Future<void> _showOrderFollowup() async {
    final service = OrderService.instance;
    try {
      final orders = await service.getOrders();
      if (!mounted) return;
      final selected = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Suivre les commandes'),
          children: [
            if (orders.isEmpty)
              const ListTile(title: Text('Aucune commande à afficher.')),
            for (final order in orders)
              ListTile(
                title: Text(order['order_number'] as String),
                subtitle: Text(
                  (order['customers'] as Map?)?['company_name'] as String? ??
                      'Client non renseigné',
                ),
                trailing: Text(
                  _canPlanDelivery(order)
                      ? 'Planifier la livraison'
                      : _orderNextStatus[order['order_status']]?.$2 ??
                          'Consulter',
                ),
                onTap: () => Navigator.pop(context, order),
              ),
          ],
        ),
      );
      if (!mounted || selected == null) return;
      if (_canPlanDelivery(selected)) {
        await _planDelivery(selected);
        return;
      }
      final next = _orderNextStatus[selected['order_status']];
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Commande ${selected['order_number']}'),
          content: Text(next?.$2 ??
              'Cette commande a atteint une étape gérée par la livraison ou est clôturée.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Fermer'),
            ),
            if (next != null)
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(next.$2),
              ),
          ],
        ),
      );
      if (confirmed != true || next == null || !mounted) return;
      await service.updateOrderStatus(selected['id'] as String, next.$1);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Statut de la commande mis à jour.')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Impossible de suivre cette commande.')),
      );
    }
  }

  bool _canPlanDelivery(Map<String, dynamic> order) =>
      RoleService.instance.hasPermission('deliveries.manage') &&
      order['order_status'] == 'shipped';

  Future<void> _planDelivery(Map<String, dynamic> order) async {
    final service = DeliveryService.instance;
    final warehouseId = order['warehouse_id'] as String?;
    final drivers = warehouseId == null
        ? <Map<String, dynamic>>[]
        : await service.getActiveDrivers(warehouseId);
    if (!mounted) return;
    if (drivers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Aucun livreur actif dans le dépôt de la commande.')));
      return;
    }
    String? driverId;
    final customer = order['customers'] as Map?;
    var address = [
      for (final key in [
        'address',
        'quartier',
        'commune',
        'city',
        'postal_code'
      ])
        if (customer?[key] case final String value when value.trim().isNotEmpty)
          value.trim(),
    ].join(', ');
    var routeDate = DateUtils.dateOnly(DateTime.now());
    final planned = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (dialogContext, update) => AlertDialog(
          title: Text('Planifier ${order['order_number']}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  decoration: const InputDecoration(labelText: 'Livreur'),
                  isExpanded: true,
                  items: [
                    for (final driver in drivers)
                      DropdownMenuItem(
                        value: driver['id'] as String,
                        child:
                            Text(driver['full_name'] as String? ?? 'Livreur'),
                      ),
                  ],
                  onChanged: (value) => update(() => driverId = value),
                ),
                TextFormField(
                  initialValue: address,
                  decoration:
                      const InputDecoration(labelText: 'Adresse de livraison'),
                  maxLength: 500,
                  buildCounter: (_,
                          {required currentLength,
                          required isFocused,
                          maxLength}) =>
                      null,
                  onChanged: (value) => update(() => address = value.trim()),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.calendar_today),
                  label: Text(ReportFormat.date(
                      routeDate.toIso8601String().substring(0, 10))),
                  onPressed: () async {
                    final date = await showDatePicker(
                      context: dialogContext,
                      initialDate: routeDate,
                      firstDate: DateUtils.dateOnly(DateTime.now()),
                      lastDate: DateTime.now().add(const Duration(days: 365)),
                    );
                    if (date != null && dialogContext.mounted) {
                      update(() => routeDate = date);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Fermer'),
            ),
            FilledButton(
              onPressed: driverId == null || address.isEmpty
                  ? null
                  : () => Navigator.pop(dialogContext, true),
              child: const Text('Planifier la livraison'),
            ),
          ],
        ),
      ),
    );
    if (planned != true || !mounted) return;
    await service.planOrderDelivery(
      orderId: order['id'] as String,
      driverId: driverId!,
      warehouseId: warehouseId!,
      address: address,
      routeDate: routeDate.toIso8601String().substring(0, 10),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Livraison planifiée.')),
    );
  }

  bool get _canCreateCustomer =>
      RoleService.instance.hasPermission('customers.full') ||
      RoleService.instance.hasPermission('customers.assigned') ||
      RoleService.instance.hasPermission('customers.manage');

  Future<void> _selectCustomer(Map<String, dynamic> customer,
      {String? currency}) async {
    if (_repricing || _isProcessing) return;
    final targetCurrency = currency ?? _orderCurrency;
    if (_selectedCustomer?['id'] == customer['id'] &&
        targetCurrency == _orderCurrency) {
      setState(() => _step = 1);
      return;
    }
    setState(() => _repricing = true);
    try {
      final prices = await Future.wait([
        for (final item in _orderItems)
          OrderService.instance.getOrderUnitPrice(
            customerId: customer['id'] as String,
            productId: item['productId'] as String,
            currency: targetCurrency,
            unit: item['saleUnit'] as String,
          ),
      ]);
      if (!mounted) return;
      setState(() {
        for (var i = 0; i < prices.length; i++) {
          _orderItems[i]['unitPrice'] = prices[i];
          final product = _products.firstWhere(
              (product) => product['id'] == _orderItems[i]['productId']);
          _orderItems[i]['maxStock'] = _stockAtCustomerSite(product, customer);
        }
        if (_orderCurrency != targetCurrency) _discountInput = '';
        _orderCurrency = targetCurrency;
        _selectedCustomer = customer;
        _step = 1;
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Tarifs indisponibles. La sélection et le panier ont été conservés.')),
        );
      }
    } finally {
      if (mounted) setState(() => _repricing = false);
    }
  }

  Future<void> _createCustomer() async {
    final saved = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => const FractionallySizedBox(
        heightFactor: .88,
        child: CustomerForm(quickCreate: true),
      ),
    );
    if (!mounted || saved == null) return;
    final customer = _mapCustomerForUi(saved);
    setState(() => _customers = [..._customers, customer]);
    await _selectCustomer(customer);
  }

  Widget _customerStep() {
    final results = _customers
        .where((customer) => ['name', 'phone', 'email'].any((key) =>
            (customer[key] as String).toLowerCase().contains(_customerQuery)))
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: TextFormField(
                  initialValue: _customerQuery,
                  onChanged: (value) => setState(
                      () => _customerQuery = value.trim().toLowerCase()),
                  decoration: const InputDecoration(
                      labelText: 'Rechercher un client',
                      prefixIcon: Icon(Icons.search)),
                ),
              ),
              if (_canCreateCustomer)
                TextButton.icon(
                  onPressed: _repricing ? null : _createCustomer,
                  icon: const Icon(Icons.person_add_outlined),
                  label: const Text('Nouveau client'),
                ),
            ],
          ),
        ),
        if (_repricing) const LinearProgressIndicator(),
        Expanded(
          child: results.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      _customers.isEmpty
                          ? 'Aucun client actif ne vous est attribué. Créez un client pour commencer la commande.'
                          : 'Aucun client ne correspond à la recherche.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: results.length,
                  itemBuilder: (context, index) {
                    final customer = results[index];
                    return ListTile(
                      title: Text(customer['name'] as String),
                      subtitle: Text(customer['phone'] as String),
                      trailing: const Icon(Icons.chevron_right),
                      onTap:
                          _repricing ? null : () => _selectCustomer(customer),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _handleCreateOrder() async {
    if (_isProcessing || _repricing) return;
    final discount = _parseDiscount();
    if (discount == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'Saisissez une remise valide, inférieure ou égale au sous-total.'),
      ));
      return;
    }
    if (_orderItems.any((item) => !_quantityFits(item['quantity'] as int,
        item['saleFactor'] as int, item['maxStock'] as int?, item['productId'],
        replacing: item))) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Ajustez les quantités au stock du site du client.'),
      ));
      return;
    }
    if (_orderItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Veuillez ajouter au moins un produit'),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      return;
    }

    if (_selectedCustomer == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Veuillez sélectionner un client'),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      return;
    }

    setState(() {
      _isProcessing = true;
    });

    try {
      final items = _orderItems
          .map((item) => {
                'product_id': item['productId'] as String,
                'quantity': item['quantity'] as int,
                'sale_unit_price': item['unitPrice'] as double,
                'unit': item['saleUnit'] as String,
                'base_units_per_sale_unit': item['saleFactor'] as int,
              })
          .toList();

      final order = await OrderService.instance.createOrder(
        customerId: _selectedCustomer!['id'] as String,
        items: items,
        currency: _orderCurrency,
        discount: discount,
      );

      if (!mounted) return;

      setState(() {
        _isProcessing = false;
        _orderItems.clear();
        _discountInput = '';
        _savedOrder = order;
        _step = 3;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _isProcessing = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e.toString().replaceFirst('Exception: ', ''),
          ),
          backgroundColor: Theme.of(context).colorScheme.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Map<String, dynamic>? _savedOrder;
  bool _printingOrder = false;

  Future<void> _printOrder() async {
    if (_printingOrder) return;
    setState(() => _printingOrder = true);
    try {
      final order = await OrderService.instance
          .getOrderForPrint(_savedOrder!['id'] as String);
      if (order == null) throw const FormatException('Commande indisponible');
      if (mounted) await const OrderPrintService().printOrder(order);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Impression indisponible. La commande a bien été enregistrée.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _printingOrder = false);
    }
  }

  bool _exitPromptOpen = false;

  Future<void> _leaveOrder() async {
    if (_isProcessing || _exitPromptOpen) return;
    if (_orderItems.isNotEmpty) {
      _exitPromptOpen = true;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Quitter la commande ?'),
          content:
              const Text('Vos modifications non enregistrées seront perdues.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Quitter'),
            ),
          ],
        ),
      );
      _exitPromptOpen = false;
      if (confirmed != true || !mounted) return;
    }
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    } else {
      final home = RoleService.instance.getHomeRoute();
      navigator.pushReplacementNamed(
          home == '/sales-order-processing' ? '/main-dashboard' : home);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _leaveOrder();
        },
        child: _buildOrderScreen(context),
      );

  Widget _buildOrderScreen(BuildContext context) {
    final theme = Theme.of(context);

    if (_isLoadingData) {
      return Scaffold(
        appBar: CustomAppBar(
          title: 'Nouvelle commande',
          variant: CustomAppBarVariant.detail,
          showBackButton: true,
          onBackPressed: _leaveOrder,
        ),
        body: const Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    if (_loadError != null) {
      return Scaffold(
        appBar: CustomAppBar(
          title: 'Nouvelle commande',
          variant: CustomAppBarVariant.detail,
          showBackButton: true,
          onBackPressed: _leaveOrder,
        ),
        body: ScreenStateView.error(
          message: _loadError!,
          onAction: _loadInitialData,
        ),
      );
    }

    final subtotal = _calculateSubtotal();
    final discount = _calculateDiscount();
    final tax = _calculateTax();
    final total = _calculateTotal();

    return Scaffold(
      appBar: CustomAppBar(
        title: 'Nouvelle commande',
        variant: CustomAppBarVariant.detail,
        showBackButton: true,
        onBackPressed: _leaveOrder,
        actions: [
          if (RoleService.instance.canViewAllOrders)
            IconButton(
                icon: const Icon(Icons.list_alt),
                tooltip: 'Suivre les commandes',
                onPressed: _isProcessing ? null : _showOrderFollowup),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                'Étape ${_step + 1} sur 4 · ${[
                  'Client',
                  'Produits',
                  'Récapitulatif',
                  'Confirmation'
                ][_step]}',
                style: theme.textTheme.titleSmall,
              ),
            ),
            if (_step == 0) Expanded(child: _customerStep()),
            if (_step == 1 || _step == 2) ...[
              ListTile(
                title: Text(_selectedCustomer!['name'] as String),
                trailing: TextButton(
                  onPressed: _isProcessing || _repricing
                      ? null
                      : () => setState(() => _step = 0),
                  child: const Text('Changer de client'),
                ),
              ),
              if (_repricing) const LinearProgressIndicator(),
            ],
            if (_step == 1) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DropdownButton<String>(
                  value: _orderCurrency,
                  items: const [
                    DropdownMenuItem(
                        value: 'CDF', child: Text('Commande en CDF')),
                    DropdownMenuItem(
                        value: 'USD', child: Text('Commande en USD')),
                  ],
                  onChanged: _repricing
                      ? null
                      : (currency) {
                          if (currency != null) {
                            _selectCustomer(_selectedCustomer!,
                                currency: currency);
                          }
                        },
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: ProductSelectionSection(products: [
                    for (final product in _products)
                      {
                        ...product,
                        'stock':
                            _stockAtCustomerSite(product, _selectedCustomer)
                      }
                  ], onProductAdd: _handleProductAdd),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed: _orderItems.isEmpty || _repricing
                      ? null
                      : () => setState(() => _step = 2),
                  icon: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    transitionBuilder: (child, animation) =>
                        ScaleTransition(scale: animation, child: child),
                    child: Icon(Icons.shopping_basket_outlined,
                        key: ValueKey(_cartPulse)),
                  ),
                  label: Text(
                      'Panier : ${_orderItems.length} article${_orderItems.length == 1 ? '' : 's'}'),
                ),
              ),
            ],
            if (_step == 2)
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 12),
                  children: [
                    TextButton.icon(
                      onPressed: _isProcessing
                          ? null
                          : () => setState(() => _step = 1),
                      icon: const Icon(Icons.arrow_back),
                      label: const Text('Ajouter des produits'),
                    ),
                    if (_orderItems.isEmpty)
                      const Center(child: Text('Panier : 0 article'))
                    else ...[
                      IgnorePointer(
                        ignoring: _isProcessing,
                        child: OrderItemsList(
                          orderItems: _orderItems,
                          currency: _orderCurrency,
                          onQuantityChange: _handleQuantityChange,
                          onSaleUnitChange: _handleSaleUnitChange,
                          onRemove: _handleRemoveItem,
                          onEdit: _handleEditItem,
                        ),
                      ),
                      if (RoleService.instance.hasPermission('orders.discount'))
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: TextFormField(
                            initialValue: _discountInput,
                            enabled: !_isProcessing,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: InputDecoration(
                                labelText: 'Remise ($_orderCurrency)',
                                errorText: _parseDiscount() == null
                                    ? 'Montant de remise invalide'
                                    : null),
                            onChanged: (value) =>
                                setState(() => _discountInput = value),
                          ),
                        ),
                      if (RoleService.instance.hasPermission('sales.pos'))
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: CashChangePreview(
                              key: ValueKey(_orderCurrency),
                              currency: _orderCurrency,
                              due: total),
                        ),
                      OrderSummaryCard(
                        subtotal: subtotal,
                        discount: discount,
                        tax: tax,
                        total: total,
                        currency: _orderCurrency,
                        onCreateOrder: _handleCreateOrder,
                        isProcessing: _isProcessing,
                      ),
                    ],
                  ],
                ),
              ),
            if (_step == 3)
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Icon(Icons.check_circle_outline, size: 40),
                    Text('Commande créée',
                        style: theme.textTheme.titleLarge,
                        textAlign: TextAlign.center),
                    Text(_savedOrder?['order_number']?.toString() ?? '',
                        textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    if (_selectedCustomer?['name'] case final String name)
                      Text(name, textAlign: TextAlign.center),
                    if (_savedOrder?['total_amount'] case final num total)
                      Text(ReportFormat.money(total, _orderCurrency),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: _printingOrder ? null : _printOrder,
                      icon: const Icon(Icons.print_outlined),
                      label: Text(_printingOrder
                          ? 'Préparation…'
                          : 'Imprimer le bon de commande'),
                    ),
                    TextButton(
                      onPressed: _printingOrder
                          ? null
                          : () => setState(() {
                                _step = 0;
                                _selectedCustomer = null;
                                _customerQuery = '';
                                _savedOrder = null;
                              }),
                      child: const Text('Créer une autre commande'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
