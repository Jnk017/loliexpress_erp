import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/custom_icon_widget.dart';

class KpiCardWidget extends StatelessWidget {
  final String title;
  final String value;
  final String? currency;
  final String? subtitle;
  final String change;
  final bool isPositive;
  final String icon;
  final VoidCallback? onTap;

  const KpiCardWidget({
    super.key,
    required this.title,
    required this.value,
    this.currency,
    this.subtitle,
    required this.change,
    required this.isPositive,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final colors = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.spaceLarge),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CustomIconWidget(
                  iconName: icon, color: colors.onSurfaceVariant, size: 21),
              const SizedBox(height: AppTheme.spaceMedium),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  currency == null ? value : '$value $currency',
                  maxLines: 1,
                  softWrap: false,
                  style: theme.textTheme.titleLarge?.copyWith(
                    height: 1.2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(height: AppTheme.spaceSmall),
              Text(title, style: theme.textTheme.titleSmall),
              if (subtitle != null)
                Text(subtitle!, style: theme.textTheme.bodySmall),
              if (change.trim().isNotEmpty) ...[
                const SizedBox(height: AppTheme.spaceSmall),
                Text(change,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: isPositive
                          ? AppTheme.positive(context)
                          : colors.error,
                    )),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
