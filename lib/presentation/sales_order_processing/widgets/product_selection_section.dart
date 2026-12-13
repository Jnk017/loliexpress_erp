import 'package:flutter/material.dart';
import 'package:sizer/sizer.dart';

import '../../../core/app_export.dart';

/// Product selection section widget
/// Displays searchable products from the catalogue.
class ProductSelectionSection extends StatefulWidget {
  final List<Map<String, dynamic>> products;
  final Function(Map<String, dynamic>) onProductAdd;

  const ProductSelectionSection({
    super.key,
    required this.products,
    required this.onProductAdd,
  });

  @override
  State<ProductSelectionSection> createState() =>
      _ProductSelectionSectionState();
}

class _ProductSelectionSectionState extends State<ProductSelectionSection> {
  final TextEditingController _searchController = TextEditingController();
  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final query = _searchController.text.trim().toLowerCase();
    final filteredProducts = widget.products.where((product) {
      return (product['name'] as String).toLowerCase().contains(query) ||
          (product['code'] as String).toLowerCase().contains(query);
    }).toList();

    return Card(
      margin: EdgeInsets.symmetric(horizontal: 4.w, vertical: 1.h),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Text(
              'Sélection de produits',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          // Search field
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 4.w),
            child: TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Rechercher un produit…',
                prefixIcon: CustomIconWidget(
                  iconName: 'search',
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 20,
                ),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: CustomIconWidget(
                          iconName: 'clear',
                          color: theme.colorScheme.onSurfaceVariant,
                          size: 20,
                        ),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {});
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 4.w,
                  vertical: 1.5.h,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          // Product list
          Container(
            constraints: const BoxConstraints(maxHeight: 260),
            child: filteredProducts.isEmpty
                ? Align(
                    alignment: Alignment.topLeft,
                    heightFactor: 1,
                    child: Padding(
                      padding: EdgeInsets.all(4.w),
                      child: Text(
                        widget.products.isEmpty
                            ? 'Aucun produit actif dans le catalogue.'
                            : 'Aucun produit ne correspond à cette recherche.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    primary: false,
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 4),
                    itemCount: filteredProducts.length,
                    separatorBuilder: (context, index) => Divider(
                      height: 1,
                      color: theme.colorScheme.outline.withValues(alpha: 0.2),
                    ),
                    itemBuilder: (context, index) {
                      final product = filteredProducts[index];
                      return _buildProductItem(context, product);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildProductItem(BuildContext context, Map<String, dynamic> product) {
    final theme = Theme.of(context);
    final cataloguePrice = product["price"] as num;
    final stock = product["stock"] as int?;
    final isLowStock = stock != null && stock < 10;

    return InkWell(
      onTap: () => widget.onProductAdd(product),
      child: Padding(
        padding: EdgeInsets.all(4.w),
        child: Row(
          children: [
            // Product image
            Container(
              width: 15.w,
              height: 15.w,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: theme.colorScheme.outline.withValues(alpha: 0.3),
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: (product['image'] as String).isEmpty
                    ? const Icon(Icons.inventory_2_outlined)
                    : CustomImageWidget(
                        imageUrl: product["image"] as String,
                        width: 15.w,
                        height: 15.w,
                        fit: BoxFit.cover,
                        semanticLabel: product["semanticLabel"] as String,
                      ),
              ),
            ),
            SizedBox(width: 3.w),
            // Product details
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    product["name"] as String,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SizedBox(height: 0.5.h),
                  Text(
                    'Code: ${product["code"]}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(height: 0.5.h),
                  Text(
                    'Catalogue ${cataloguePrice.toStringAsFixed(2)} ${product["currency"] ?? 'CDF'}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  SizedBox(height: 0.5.h),
                  Row(
                    children: [
                      CustomIconWidget(
                        iconName: 'inventory_2',
                        color: isLowStock
                            ? theme.colorScheme.error
                            : theme.colorScheme.onSurfaceVariant,
                        size: 14,
                      ),
                      SizedBox(width: 1.w),
                      Text(
                        stock == null
                            ? 'Stock non communiqué'
                            : '$stock en stock',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isLowStock
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Add button
            IconButton(
              tooltip: "Ajouter ${product['name']} au panier",
              icon: CustomIconWidget(
                iconName: 'add_circle',
                color: theme.colorScheme.primary,
                size: 28,
              ),
              onPressed: () => widget.onProductAdd(product),
            ),
          ],
        ),
      ),
    );
  }
}
