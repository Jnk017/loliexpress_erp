import 'package:flutter/material.dart';

import '../../../models/invoice_payment_settings.dart';
import '../../../services/company_settings_service.dart';

Future<void> editInvoicePaymentSettings(
  BuildContext context, {
  CompanySettingsService service = const CompanySettingsService(),
}) async {
  final InvoicePaymentSettings? saved;
  try {
    saved = await service.findInvoicePaymentSettings();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Conditions de paiement indisponibles.'),
      ));
    }
    return;
  }
  if (!context.mounted) return;
  final settings = saved ?? InvoicePaymentSettings.initialDraft;
  final modes = settings.modes.toSet();
  final conditions = Map<String, String>.from(settings.terms);
  var delays = settings.days.join(', ');
  var defaultMode = settings.defaultMode;
  var defaultDays = settings.defaultDays.toString();
  var busy = false;
  String? error;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialog) => StatefulBuilder(
      builder: (_, update) => AlertDialog(
        scrollable: true,
        title: Text(saved == null
            ? 'Configurer les conditions de paiement'
            : 'Conditions de paiement'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in InvoicePaymentSettings.labels.entries)
              CheckboxListTile(
                title: Text(entry.value),
                value: modes.contains(entry.key),
                onChanged: busy
                    ? null
                    : (enabled) => update(() {
                          if (enabled == true) {
                            modes.add(entry.key);
                          } else if (modes.length > 1) {
                            modes.remove(entry.key);
                            if (!modes.contains(defaultMode)) {
                              defaultMode = modes.first;
                            }
                          }
                        }),
              ),
            DropdownButtonFormField<String>(
              key: ValueKey(defaultMode),
              initialValue: defaultMode,
              decoration: const InputDecoration(labelText: 'Mode par défaut'),
              items: [
                for (final mode in modes)
                  DropdownMenuItem(
                      value: mode,
                      child: Text(InvoicePaymentSettings.labels[mode]!)),
              ],
              onChanged:
                  busy ? null : (value) => update(() => defaultMode = value!),
            ),
            TextFormField(
              initialValue: delays,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: 'Délais disponibles (jours)',
                helperText: 'Séparez les délais par des virgules.',
              ),
              onChanged: (value) => delays = value,
            ),
            TextFormField(
              initialValue: defaultDays,
              enabled: !busy,
              keyboardType: TextInputType.number,
              decoration:
                  const InputDecoration(labelText: 'Délai par défaut (jours)'),
              onChanged: (value) => defaultDays = value,
            ),
            for (final entry in InvoicePaymentSettings.labels.entries)
              TextFormField(
                initialValue: conditions[entry.key],
                enabled: !busy,
                maxLength: 4000,
                maxLines: 2,
                decoration:
                    InputDecoration(labelText: entry.value, counterText: ''),
                onChanged: (value) => conditions[entry.key] = value.trim(),
              ),
            if (error != null)
              Text(error!,
                  style: TextStyle(color: Theme.of(dialog).colorScheme.error)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(dialog),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    final parsed = delays
                        .split(',')
                        .map((day) => int.tryParse(day.trim()))
                        .toSet();
                    final defaultDelay = int.tryParse(defaultDays.trim());
                    if (parsed.any(
                            (day) => day == null || day < 1 || day > 365) ||
                        !parsed.contains(defaultDelay)) {
                      update(() => error =
                          'Saisissez des délais de 1 à 365 jours et choisissez un délai par défaut dans la liste.');
                      return;
                    }
                    update(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await service
                          .saveInvoicePaymentSettings(InvoicePaymentSettings(
                        modes: modes.toList(),
                        days: parsed.whereType<int>().toList()..sort(),
                        defaultMode: defaultMode,
                        defaultDays: defaultDelay!,
                        terms: conditions,
                      ));
                      if (dialog.mounted) Navigator.pop(dialog);
                    } catch (_) {
                      if (dialog.mounted) {
                        update(() {
                          busy = false;
                          error = 'Enregistrement impossible. Réessayez.';
                        });
                      }
                    }
                  },
            child: Text(busy ? 'Enregistrement…' : 'Enregistrer'),
          ),
        ],
      ),
    ),
  );
}
