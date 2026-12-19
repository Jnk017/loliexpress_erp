import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class WorkspaceActionCard extends StatelessWidget {
  const WorkspaceActionCard({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.accent,
  });

  final String label;
  final Widget icon;
  final VoidCallback? onPressed;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.spaceMedium),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: accent?.withValues(alpha: 0.13) ??
                      theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppTheme.fieldRadius),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: IconTheme.merge(
                    data: IconThemeData(
                        size: 20, color: theme.colorScheme.onSurface),
                    child: ExcludeSemantics(child: icon),
                  ),
                ),
              ),
              const SizedBox(height: AppTheme.spaceSmall),
              Text(label, style: theme.textTheme.titleSmall),
            ],
          ),
        ),
      ),
    );
  }
}
