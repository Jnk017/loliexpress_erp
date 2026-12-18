import '../../widgets/master_change_workflow.dart';
import 'package:flutter/material.dart';
import 'package:sizer/sizer.dart';

import '../../services/product_service.dart';
import '../../services/role_service.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_bottom_bar.dart';
import './widgets/add_product_dialog_widget.dart';
import './widgets/empty_state_widget.dart';
import './widgets/filter_bottom_sheet_widget.dart';
import './widgets/product_card_widget.dart';
import './widgets/search_bar_widget.dart';

class ProductCatalog extends StatefulWidget {
  const ProductCatalog({super.key});

  @override
  State<ProductCatalog> createState() => _ProductCatalogState();
}

class _ProductCatalogState extends State<ProductCatalog> {
  final TextEditingController _searchController = TextEditingController();
  final ProductService _productService = ProductService.instance;

  bool get _b2b => RoleService.instance.hasPermission('compat.b2b_customer');
  bool _isLoading = true;
  bool _hasError = false;
  String _errorMessage = '';
  String _searchQuery = '';
  int _loadGeneration = 0;

  List<Map<String, dynamic>> _allProducts = [];

  Map<String, dynamic> _currentFilters = {
    'category': 'Toutes',
    'supplier': 'Tous',
    'stockStatus': 'Tous',
    'sortBy': 'Nom (A-Z)',
    'showExpiringSoon': false,
  };

  @override
  void initState() {
    super.initState();
    _loadProducts();
  }

  Future<void> _loadProducts() async {
    final generation = ++_loadGeneration;
    setState(() {
      _isLoading = true;
      _hasError = false;
    });

    try {
      final categoryId = _currentFilters['category'] != 'Toutes'
          ? _currentFilters['category'] as String?
          : null;

      final products = _b2b
          ? await _productService.getB2bProducts(
              search: _searchQuery.isEmpty ? null : _searchQuery)
          : await _productService.getProducts(
              includeStock: RoleService.instance.hasPermission('stock.read'),
              search: _searchQuery.isNotEmpty ? _searchQuery : null,
              categoryId: categoryId is String && categoryId.contains('-')
                  ? categoryId
                  : null,
            );

      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _allProducts = products;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
        _errorMessage = 'Le catalogue n’a pas pu être chargé.';
      });
    }
  }

  List<Map<String, dynamic>> get _filteredProducts {
    List<Map<String, dynamic>> filtered = List.from(_allProducts);

    if (_searchQuery.isNotEmpty) {
      filtered = filtered.where((product) {
        final name = (product['name'] as String? ?? '').toLowerCase();
        final sku = (product['sku'] as String? ?? '').toLowerCase();
        final barcode = (product['barcode'] as String? ?? '').toLowerCase();
        final query = _searchQuery.toLowerCase();
        return name.contains(query) ||
            sku.contains(query) ||
            barcode.contains(query);
      }).toList();
    }

    if (_currentFilters['category'] != 'Toutes') {
      final filterCategory = _currentFilters['category'] as String;
      filtered = filtered.where((product) {
        final catData = product['product_categories'];
        if (catData is Map) {
          return catData['name'] == filterCategory;
        }
        return false;
      }).toList();
    }

    if (_currentFilters['stockStatus'] != 'Tous') {
      filtered = filtered.where((product) {
        if (_b2b) {
          final available = product['b2b_in_stock'];
          return switch (_currentFilters['stockStatus']) {
            'Suffisant' => available == true,
            'Critique' => available == false,
            _ => false,
          };
        }
        final stock =
            (product['current_stock'] ?? product['currentStock']) as num?;
        if (stock == null) return false;
        final minStock =
            (product['min_stock_level'] ?? product['minStock'] ?? 0) as num;
        final criticalStock = (product['critical_stock_level'] ??
            product['criticalStock'] ??
            0) as num;

        switch (_currentFilters['stockStatus']) {
          case 'Suffisant':
            return stock > minStock;
          case 'Faible':
            return stock <= minStock && stock > criticalStock;
          case 'Critique':
            return stock <= criticalStock;
          default:
            return true;
        }
      }).toList();
    }

    final sortBy = _currentFilters['sortBy'] as String;
    if (sortBy.contains('Nom (A-Z)')) {
      filtered.sort((a, b) =>
          (a['name'] as String? ?? '').compareTo(b['name'] as String? ?? ''));
    } else if (sortBy.contains('Nom (Z-A)')) {
      filtered.sort((a, b) =>
          (b['name'] as String? ?? '').compareTo(a['name'] as String? ?? ''));
    } else if (sortBy.contains('Prix (Croissant)')) {
      filtered.sort((a, b) {
        final priceA = (a['unit_price'] ?? a['price'] ?? 0) as num;
        final priceB = (b['unit_price'] ?? b['price'] ?? 0) as num;
        return priceA.compareTo(priceB);
      });
    } else if (sortBy.contains('Prix (Décroissant)')) {
      filtered.sort((a, b) {
        final priceA = (a['unit_price'] ?? a['price'] ?? 0) as num;
        final priceB = (b['unit_price'] ?? b['price'] ?? 0) as num;
        return priceB.compareTo(priceA);
      });
    } else if (sortBy.contains('Stock (Croissant)')) {
      filtered.sort((a, b) {
        final stockA = (a['current_stock'] ?? a['currentStock'] ?? 0) as num;
        final stockB = (b['current_stock'] ?? b['currentStock'] ?? 0) as num;
        return stockA.compareTo(stockB);
      });
    } else if (sortBy.contains('Stock (Décroissant)')) {
      filtered.sort((a, b) {
        final stockA = (a['current_stock'] ?? a['currentStock'] ?? 0) as num;
        final stockB = (b['current_stock'] ?? b['currentStock'] ?? 0) as num;
        return stockB.compareTo(stockA);
      });
    }

    return filtered;
  }

  Future<void> _refreshProducts() async {
    await _loadProducts();
  }

  void _onSearchChanged(String value) {
    setState(() => _searchQuery = value);
    if (_b2b) _loadProducts();
  }

  void _showFilterBottomSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => SizedBox(
        height: 80.h,
        child: FilterBottomSheetWidget(
          currentFilters: _currentFilters,
          onApplyFilters: (filters) {
            setState(() => _currentFilters = filters);
          },
        ),
      ),
    );
  }

  bool get _canProposeProduct =>
      RoleService.instance.hasPermission('stock.manage') ||
      RoleService.instance.hasPermission('catalog.manage');

  Future<void> _editProduct(Map<String, dynamic> product) async {
    if (MasterChanges.reviewer) {
      await _openAddProductDialog(product: product);
      return;
    }
    final submitted = await showMasterRecordEditor(context,
        entity: 'product',
        title: 'Modifier le produit',
        row: product,
        fields: const {
          'name': 'Nom',
          'sku': 'SKU',
          'barcode': 'Code-barres',
          'description': 'Description'
        });
    if (submitted && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Demande envoyée pour validation.')));
    }
  }

  Future<void> _openAddProductDialog({Map<String, dynamic>? product}) async {
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => AddProductDialogWidget(
          existingProduct: product,
        ),
      ),
    );

    if (result == true) {
      _refreshProducts();
    }
  }

  Map<String, dynamic> _adaptProductForCard(Map<String, dynamic> product) {
    return {
      'id': product['id'] ?? '',
      'name': product['name'] ?? 'Sans nom',
      'sku': product['sku'] ?? '',
      'currentStock': product['current_stock'] ?? product['currentStock'],
      'minStock': product['min_stock_level'] ?? product['minStock'] ?? 0,
      'criticalStock':
          product['critical_stock_level'] ?? product['criticalStock'] ?? 0,
      'price': product['unit_price'] ?? product['price'] ?? 0,
      if (_b2b) 'b2bAvailability': product['b2b_in_stock'],
      'negotiated': product['negotiated'] == true,
      'packaged_prices': _b2b
          ? product['packaged_prices']
          : [
              for (final entry in ((product['sale_packaged_prices'] as Map?) ??
                      const <String, num>{})
                  .entries)
                {
                  'unit': entry.key,
                  'price': entry.value,
                  'currency': product['currency'] ?? 'CDF',
                },
            ],
      'currency': product['currency'] ?? 'CDF',
      'category': product['product_categories'] is Map
          ? product['product_categories']['name'] ?? 'Non classé'
          : 'Non classé',
      'supplier': product['supplier'] ?? '',
      'image': product['image_url'] ?? product['image'] ?? '',
      'semanticLabel': product['name'] ?? 'Image du produit',
      'lowStockAlertEnabled': product['low_stock_alert_enabled'] ?? false,
      'expiryDate': product['expiry_date'] != null
          ? DateTime.tryParse(product['expiry_date']) ??
              DateTime.now().add(const Duration(days: 365))
          : DateTime.now().add(const Duration(days: 365)),
    };
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final filteredProducts = _filteredProducts;

    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: CustomAppBar(title: 'Catalogue Produits'),
      ),
      body: Column(
        children: [
          if (_b2b || RoleService.instance.canEditPrices)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: FilledButton.icon(
                onPressed: _b2b
                    ? () =>
                        Navigator.pushNamed(context, '/sales-order-processing')
                    : () => _openAddProductDialog(),
                icon: Icon(_b2b ? Icons.shopping_bag_outlined : Icons.add),
                label:
                    Text(_b2b ? 'Passer une commande' : 'Ajouter un produit'),
              ),
            ),
          SearchBarWidget(
            controller: _searchController,
            onChanged: _onSearchChanged,
            onFilter: _showFilterBottomSheet,
          ),
          Expanded(
            child: _buildBody(theme, colorScheme, filteredProducts),
          ),
        ],
      ),
      bottomNavigationBar: const CustomBottomBar(currentIndex: 1),
    );
  }

  Widget _buildBody(
    ThemeData theme,
    ColorScheme colorScheme,
    List<Map<String, dynamic>> filteredProducts,
  ) {
    if (_isLoading) {
      return Center(
        child: CircularProgressIndicator(color: colorScheme.primary),
      );
    }

    if (_hasError) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(8.w),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.error_outline,
                size: 60,
                color: colorScheme.error,
              ),
              SizedBox(height: 2.h),
              Text(
                'Erreur de chargement',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colorScheme.error,
                ),
              ),
              SizedBox(height: 1.h),
              Text(
                _errorMessage,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              SizedBox(height: 3.h),
              ElevatedButton.icon(
                onPressed: _refreshProducts,
                icon: const Icon(Icons.refresh),
                label: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }

    if (filteredProducts.isEmpty) {
      return EmptyStateWidget(
        subtitle: _b2b
            ? 'Aucun produit disponible pour le moment. Contactez votre commercial ou revenez plus tard.'
            : null,
        message:
            _searchQuery.isNotEmpty || _currentFilters['category'] != 'Toutes'
                ? 'Aucun produit trouvé'
                : 'Aucun produit dans le catalogue',
        actionText:
            _searchQuery.isNotEmpty || _currentFilters['category'] != 'Toutes'
                ? 'Ajuster les filtres'
                : 'Ajouter un produit',
        showFilterAdjustment:
            _searchQuery.isNotEmpty || _currentFilters['category'] != 'Toutes',
        onActionPressed:
            _searchQuery.isNotEmpty || _currentFilters['category'] != 'Toutes'
                ? _showFilterBottomSheet
                : RoleService.instance.canEditPrices
                    ? () => _openAddProductDialog()
                    : null,
      );
    }

    return RefreshIndicator(
      onRefresh: _refreshProducts,
      color: colorScheme.primary,
      child: ListView.builder(
        padding: EdgeInsets.only(bottom: 12.h),
        itemCount: filteredProducts.length,
        itemBuilder: (context, index) {
          final product = filteredProducts[index];
          final adaptedProduct = _adaptProductForCard(product);
          return ProductCardWidget(
            product: adaptedProduct,
            onEdit: !_b2b && _canProposeProduct
                ? () => _editProduct(product)
                : null,
          );
        },
      ),
    );
  }
}
