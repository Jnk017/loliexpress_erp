import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// A small set of cards with equal columns and rows that grow with their text.
class ResponsiveCardGrid extends StatelessWidget {
  const ResponsiveCardGrid({
    super.key,
    required this.children,
    this.maxColumns = 3,
    this.minColumnWidth = 132,
  });

  final List<Widget> children;
  final int maxColumns;
  final double minColumnWidth;

  @override
  Widget build(BuildContext context) {
    const gap = AppTheme.spaceMedium;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final columns = ((constraints.maxWidth + gap) /
                (minColumnWidth * scale.clamp(1.0, 2.0) + gap))
            .floor()
            .clamp(1, maxColumns);
        return Column(
          children: [
            for (var start = 0; start < children.length; start += columns) ...[
              if (start > 0) const SizedBox(height: gap),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var column = 0; column < columns; column++) ...[
                      if (column > 0) const SizedBox(width: gap),
                      Expanded(
                        child: start + column < children.length
                            ? children[start + column]
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
