import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/report_format.dart';

Future<void> showRestaurantInvoices(BuildContext context,
    {String? initialInvoiceId}) {
  final request = Supabase.instance.client.rpc('list_restaurant_invoices');
  return showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: const Text('Factures restaurant'),
      content: SizedBox(
        width: 420,
        child: FutureBuilder<dynamic>(
          future: request,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('Factures indisponibles. Réessayez.');
            }
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final rows = snapshot.data as List;
            if (rows.isEmpty) {
              return const Text('Aucune facture restaurant accessible.');
            }
            return Column(mainAxisSize: MainAxisSize.min, children: [
              for (final row in rows)
                ExpansionTile(
                  initiallyExpanded: row['id'] == initialInvoiceId,
                  title: Text(row['invoice_number'] as String),
                  subtitle: Text(
                      '${ReportFormat.money(row['total_amount'] as num?, row['currency'] as String)} · Payée'),
                  children: [
                    ListTile(
                      title: Text(row['notes'] as String? ?? 'Restaurant'),
                      subtitle: Text(ReportFormat.date(row['invoice_date'])),
                    ),
                  ],
                ),
            ]);
          },
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialog), child: const Text('Fermer'))
      ],
    ),
  );
}
