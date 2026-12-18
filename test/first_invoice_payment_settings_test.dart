import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/models/invoice_payment_settings.dart';
import 'package:loliexpress_erp/presentation/settings_configuration/widgets/invoice_payment_settings_dialog.dart';
import 'package:loliexpress_erp/services/company_settings_service.dart';

class _EmptySettings extends CompanySettingsService {
  InvoicePaymentSettings? saved;

  @override
  Future<InvoicePaymentSettings?> findInvoicePaymentSettings() async => saved;

  @override
  Future<void> saveInvoicePaymentSettings(
    InvoicePaymentSettings settings,
  ) async {
    saved = settings;
  }
}

void main() {
  testWidgets('admin can configure payment modes on an empty workspace',
      (tester) async {
    final service = _EmptySettings();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                editInvoicePaymentSettings(context, service: service),
            child: const Text('Configurer'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Configurer'));
    await tester.pumpAndSettle();
    expect(find.text('Configurer les conditions de paiement'), findsOneWidget);
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();

    expect(service.saved?.modes, ['cash', 'delivery', 'term']);
    expect(service.saved?.days, [15, 30, 45, 60, 90]);
    expect(service.saved?.defaultMode, 'term');
    expect(service.saved?.defaultDays, 30);
  });
}
