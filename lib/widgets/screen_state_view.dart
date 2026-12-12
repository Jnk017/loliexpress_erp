import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class ScreenStateView extends StatelessWidget {
  const ScreenStateView({
    super.key,
    required this.icon,
    required this.message,
    this.title,
    this.illustration,
    this.actionLabel,
    this.onAction,
    this.isError = false,
  });

  const ScreenStateView.error({
    super.key,
    required this.message,
    required this.onAction,
  })  : icon = Icons.error_outline,
        title = null,
        illustration = null,
        actionLabel = 'Réessayer',
        isError = true;

  final IconData icon;
  final Widget? illustration;
  final String message;
  final String? title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            illustration ??
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: isError
                        ? colors.errorContainer
                        : colors.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(AppTheme.spaceSection),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppTheme.spaceLarge),
                    child: Icon(icon,
                        size: 38,
                        color: isError
                            ? colors.onErrorContainer
                            : colors.onSurfaceVariant),
                  ),
                ),
            const SizedBox(height: AppTheme.spaceLarge),
            if (title case final heading?) ...[
              Text(heading,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge),
              const SizedBox(height: AppTheme.spaceSmall),
            ],
            Text(message,
                textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
            if (onAction != null && actionLabel != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonal(
                  onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
