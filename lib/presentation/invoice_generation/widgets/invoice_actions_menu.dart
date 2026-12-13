import 'package:flutter/foundation.dart' show AsyncCallback;
import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

class InvoiceActionsMenu extends StatelessWidget {
  const InvoiceActionsMenu({
    super.key,
    this.enabled = true,
    this.onIssueFromOrder,
    this.onRecordPayment,
    this.onCreditReturnedItem,
    this.onCreditDeliveryFee,
  });

  final bool enabled;
  final AsyncCallback? onIssueFromOrder;
  final AsyncCallback? onRecordPayment;
  final AsyncCallback? onCreditReturnedItem;
  final AsyncCallback? onCreditDeliveryFee;

  @override
  Widget build(BuildContext context) {
    final actions = [
      if (onCreditReturnedItem case final action?)
        (
          Icons.assignment_return_outlined,
          'Créditer un article retourné',
          'Créer un avoir pour un article rendu.',
          action,
        ),
      if (onCreditDeliveryFee case final action?)
        (
          Icons.local_shipping_outlined,
          'Créditer des frais de livraison',
          'Créer un avoir sur les frais de livraison facturés.',
          action,
        ),
    ];

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final credits = TextButton(
      onPressed: enabled
          ? () async {
              final navigator = Navigator.of(context);
              final route = ModalBottomSheetRoute<AsyncCallback>(
                isScrollControlled: true,
                useSafeArea: true,
                barrierLabel:
                    MaterialLocalizations.of(context).modalBarrierDismissLabel,
                showDragHandle: true,
                capturedThemes: InheritedTheme.capture(
                  from: context,
                  to: navigator.context,
                ),
                sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
                    ? AnimationStyle.noAnimation
                    : null,
                builder: (sheetContext) {
                  final theme = Theme.of(sheetContext);
                  final colors = theme.colorScheme;
                  return SafeArea(
                    top: false,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight:
                            MediaQuery.sizeOf(sheetContext).height * 0.78,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            child: Text(
                              'Créer un avoir',
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                          for (var index = 0;
                              index < actions.length;
                              index++) ...[
                            if (index > 0) const Divider(height: 1),
                            ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 6,
                              ),
                              leading: Icon(
                                actions[index].$1,
                                color: colors.onSurface,
                              ),
                              title: Text(
                                actions[index].$2,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                actions[index].$3,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              onTap: () => Navigator.pop(
                                sheetContext,
                                actions[index].$4,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              );
              final selected = await navigator.push(route);
              await route.completed;
              if (context.mounted && selected != null) await selected();
            }
          : null,
      style: TextButton.styleFrom(
        foregroundColor: colors.onSurface,
        backgroundColor: colors.surfaceContainerHighest,
        disabledBackgroundColor: colors.surfaceContainerLow,
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text('Avoirs')),
          SizedBox(width: AppTheme.spaceSmall),
          Icon(Icons.keyboard_arrow_down, size: 20),
        ],
      ),
    );
    if (onIssueFromOrder == null &&
        onRecordPayment == null &&
        actions.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (onIssueFromOrder != null || onRecordPayment != null)
          LayoutBuilder(builder: (context, constraints) {
            final sideBySide = constraints.maxWidth >= 560 &&
                onIssueFromOrder != null &&
                onRecordPayment != null;
            final width = sideBySide
                ? (constraints.maxWidth - AppTheme.spaceSmall) / 2
                : constraints.maxWidth;
            return Wrap(
              spacing: AppTheme.spaceSmall,
              runSpacing: AppTheme.spaceSmall,
              children: [
                if (onIssueFromOrder case final issue?)
                  _shortcut(colors, width, Icons.shopping_cart_outlined,
                      'Émettre depuis une commande', issue),
                if (onRecordPayment case final payment?)
                  _shortcut(colors, width, Icons.payments_outlined,
                      'Encaisser une facture', payment),
              ],
            );
          }),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: AppTheme.spaceSmall),
          credits,
        ],
      ],
    );
  }

  Widget _shortcut(ColorScheme colors, double width, IconData icon,
          String label, AsyncCallback action) =>
      SizedBox(
        width: width,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            alignment: AlignmentDirectional.centerStart,
            backgroundColor: colors.surface,
            foregroundColor: colors.onSurface,
            minimumSize: const Size(0, 52),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          ),
          onPressed: enabled ? action : null,
          icon: Icon(icon, size: 22),
          label: Text(label),
        ),
      );
}
