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
      if (onIssueFromOrder case final action?)
        (
          Icons.shopping_cart_outlined,
          'Émettre depuis une commande',
          'Générer la facture à partir d’une commande existante.',
          action,
        ),
      if (onRecordPayment case final action?)
        (
          Icons.payments_outlined,
          'Encaisser une facture',
          'Enregistrer un paiement sur une facture émise.',
          action,
        ),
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
    if (actions.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return TextButton(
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
                              'Actions de facturation',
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
          Flexible(child: Text('Créer depuis…')),
          SizedBox(width: AppTheme.spaceSmall),
          Icon(Icons.keyboard_arrow_down, size: 20),
        ],
      ),
    );
  }
}
