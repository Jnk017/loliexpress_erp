import 'package:flutter/material.dart';

import '../../../models/report_format.dart';
import '../../../theme/app_theme.dart';

/// Persistent checkout actions for the manual invoice form.
class InvoiceSummaryWidget extends StatelessWidget {
  const InvoiceSummaryWidget({
    super.key,
    required this.total,
    required this.currency,
    required this.onSaveDraft,
    required this.onCreateInvoice,
    this.issued = false,
    this.isProcessing = false,
  });

  final double total;
  final String currency;
  final VoidCallback? onSaveDraft;
  final VoidCallback? onCreateInvoice;
  final bool issued;
  final bool isProcessing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        boxShadow: [
          BoxShadow(
            color: theme.shadowColor.withValues(alpha: 0.08),
            blurRadius: 18,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Total', style: theme.textTheme.labelMedium),
                Text(ReportFormat.money(total, currency),
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    )),
              ],
            ),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!issued)
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: colors.outlineVariant),
                      foregroundColor: colors.onSurface,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      minimumSize: const Size(0, 44),
                    ),
                    onPressed: isProcessing ? null : onSaveDraft,
                    child: const Text('Brouillon'),
                  ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.loliexpressRed,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: isProcessing ? null : onCreateInvoice,
                  icon: isProcessing
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          issued
                              ? Icons.picture_as_pdf_outlined
                              : Icons.receipt_long_outlined,
                          size: 18),
                  label: Text(issued ? 'Options PDF' : 'Créer la facture'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
