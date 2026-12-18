import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:intl/intl.dart';

import '../../../core/app_export.dart';

class ProductCardWidget extends StatelessWidget {
  final Map<String, dynamic> product;
  final VoidCallback? onEdit;

  const ProductCardWidget({super.key, required this.product, this.onEdit});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final currentStock = product['currentStock'] as num?;
    final int minStock = product['minStock'] as int;
    final int criticalStock = product['criticalStock'] as int;
    final b2b = product.containsKey('b2bAvailability');
    final available = product['b2bAvailability'];
    final critical = b2b
        ? available == false
        : currentStock != null && currentStock <= criticalStock;
    final low = !b2b && currentStock != null && currentStock <= minStock;
    final stockColor = critical
        ? colorScheme.onErrorContainer
        : low || (!b2b && currentStock == null)
            ? colorScheme.onSurfaceVariant
            : AppTheme.positive(context);
    final stockBackground = critical
        ? colorScheme.errorContainer
        : Color.alphaBlend(
            stockColor.withValues(alpha: 0.10), colorScheme.surface);
    final stockLabel = b2b
        ? switch (available) {
            true => 'Disponible',
            false => 'Rupture · précommande',
            _ => 'Disponibilité à confirmer',
          }
        : currentStock == null
            ? 'Disponibilité à confirmer'
            : currentStock == 0
                ? 'Rupture · 0 unité'
                : '$currentStock ${currentStock == 1 ? 'unité' : 'unités'}'
                    '${critical ? ' · Critique' : low ? ' · Stock faible' : ''}';
    final price = product['price'];
    final formattedPrice = price is num
        ? NumberFormat.decimalPattern('fr').format(price)
        : price.toString();

    return Slidable(
      key: ValueKey(product['id']),
      startActionPane: onEdit == null
          ? null
          : ActionPane(
              motion: const ScrollMotion(),
              children: [
                SlidableAction(
                  onPressed: (_) => onEdit?.call(),
                  backgroundColor: AppTheme.loliexpressRed,
                  foregroundColor: AppTheme.loliexpressWhite,
                  icon: Icons.edit_outlined,
                  label: 'Modifier',
                ),
              ],
            ),
      child: Card(
        margin: const EdgeInsets.symmetric(
          horizontal: AppTheme.spaceLarge,
          vertical: AppTheme.spaceSmall,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.spaceLarge),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  dimension: 80,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppTheme.fieldRadius),
                    child: CustomImageWidget(
                      imageUrl:
                          (product['image'] as String?)?.trim().isNotEmpty ==
                                  true
                              ? product['image'] as String
                              : 'assets/images/no-image.jpg',
                      width: 80,
                      height: 80,
                      fit: BoxFit.cover,
                      semanticLabel: product['semanticLabel'] as String,
                    ),
                  ),
                ),
                const SizedBox(width: AppTheme.spaceMedium),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        product['name'] as String,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'SKU · ${product['sku']}',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: AppTheme.spaceSmall),
                      Text(
                        '$formattedPrice ${product['currency'] ?? 'CDF'}${product['negotiated'] == true ? ' · Tarif négocié' : ''}',
                        style: theme.textTheme.titleSmall,
                      ),
                      for (final offer
                          in (product['packaged_prices'] as List? ?? const []))
                        Text(
                          '${offer['unit']} · ${NumberFormat.decimalPattern('fr').format(offer['price'])} ${offer['currency']}${offer['negotiated'] == true ? ' · Tarif négocié' : ''}',
                          style: theme.textTheme.bodySmall,
                        ),
                      const SizedBox(height: AppTheme.spaceSmall),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: stockBackground,
                          borderRadius:
                              BorderRadius.circular(AppTheme.fieldRadius),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          child: Text(
                            stockLabel,
                            style: theme.textTheme.labelMedium
                                ?.copyWith(color: stockColor),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
