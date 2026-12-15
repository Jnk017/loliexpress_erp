import 'package:flutter/material.dart';

class LoliExpressBrand extends StatelessWidget {
  static const emblemAsset = 'assets/images/loliexpress_emblem.png';

  const LoliExpressBrand({super.key, required this.width, this.onDark = false});

  final double width;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = onDark || theme.brightness == Brightness.dark;

    return Semantics(
      image: true,
      label: 'LoliExpress, Grandir ensemble',
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Image.asset(emblemAsset, width: width, height: width * 0.54),
          const SizedBox(height: 14),
          Text(
            'LOLIEXPRESS',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              color:
                  dark ? const Color(0xfff8f2f3) : theme.colorScheme.onSurface,
              fontWeight: FontWeight.w700,
              letterSpacing: 2.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'GRANDIR ENSEMBLE',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: dark ? const Color(0xffd8b5bf) : theme.colorScheme.primary,
              fontWeight: FontWeight.w500,
              letterSpacing: 2.4,
            ),
          ),
        ],
      ),
    );
  }
}
