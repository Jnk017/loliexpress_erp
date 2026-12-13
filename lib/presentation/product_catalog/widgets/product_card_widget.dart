import '../../../theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:intl/intl.dart';

import '../../../core/app_export.dart';

class ProductCardWidget extends StatelessWidget {
  final Map<String, dynamic> product;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onViewHistory;
  final VoidCallback onToggleLowStockAlert;
  final bool isSelected;

  const ProductCardWidget({
    super.key,
    required this.product,
    required this.onTap,
    required this.onEdit,
    required this.onDuplicate,
    required this.onViewHistory,
    required this.onToggleLowStockAlert,
    this.isSelected = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final int currentStock = product['currentStock'] as int;
    final int minStock = product['minStock'] as int;
    final int criticalStock = product['criticalStock'] as int;
    final critical = currentStock <= criticalStock;
    final low = currentStock <= minStock;
    final stockColor = critical
        ? colorScheme.onErrorContainer
        : low
            ? colorScheme.onSurfaceVariant
            : AppTheme.positive(context);
    final stockBackground = critical
        ? colorScheme.errorContainer
        : Color.alphaBlend(
            stockColor.withValues(alpha: 0.10), colorScheme.surface);
    final stockLabel = currentStock == 0
        ? 'Rupture · 0 unité'
        : '$currentStock ${currentStock == 1 ? 'unité' : 'unités'}'
            '${critical ? ' · Critique' : low ? ' · Stock faible' : ''}';
    final price = product['price'];
    final formattedPrice = price is num
        ? NumberFormat.decimalPattern('fr').format(price)
        : price.toString();

    return Slidable(
      key: ValueKey(product['id']),
      startActionPane: ActionPane(
        motion: const ScrollMotion(),
        children: [
          SlidableAction(
            onPressed: (_) => onEdit(),
            backgroundColor: AppTheme.loliexpressRed,
            foregroundColor: AppTheme.loliexpressWhite,
            icon: Icons.edit_outlined,
            label: 'Modifier',
          ),
          SlidableAction(
            onPressed: (_) => onDuplicate(),
            backgroundColor: colorScheme.secondary,
            foregroundColor: colorScheme.onSecondary,
            icon: Icons.content_copy,
            label: 'Dupliquer',
          ),
          SlidableAction(
            onPressed: (_) => onViewHistory(),
            backgroundColor: colorScheme.tertiary,
            foregroundColor: colorScheme.onTertiary,
            icon: Icons.history,
            label: 'Historique',
          ),
        ],
      ),
      endActionPane: ActionPane(
        motion: const ScrollMotion(),
        children: [
          SlidableAction(
            onPressed: (_) => onToggleLowStockAlert(),
            backgroundColor: colorScheme.surfaceContainerHighest,
            foregroundColor: colorScheme.onSurface,
            icon: product['lowStockAlertEnabled'] == true
                ? Icons.notifications_off_outlined
                : Icons.notifications_active_outlined,
            label: product['lowStockAlertEnabled'] == true
                ? 'Désactiver'
                : 'Activer',
          ),
        ],
      ),
      child: Card(
        margin: const EdgeInsets.symmetric(
          horizontal: AppTheme.spaceLarge,
          vertical: AppTheme.spaceSmall,
        ),
        color: isSelected ? colorScheme.surfaceContainerHighest : null,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.spaceLarge),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppTheme.fieldRadius),
                  child: CustomImageWidget(
                    imageUrl: product['image'] as String,
                    width: 80,
                    height: 80,
                    fit: BoxFit.cover,
                    semanticLabel: product['semanticLabel'] as String,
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
                        '$formattedPrice ${product['currency'] ?? 'CDF'}',
                        style: theme.textTheme.titleSmall,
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
                if (isSelected)
                  Icon(Icons.check_circle_outline,
                      color: colorScheme.primary, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
