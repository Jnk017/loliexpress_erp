import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/presentation/expenses/widgets/expense_payment_dialog.dart';
import 'package:loliexpress_erp/presentation/expenses/expenses_screen.dart';
import 'package:loliexpress_erp/services/role_service.dart';
import 'package:sizer/sizer.dart';
import 'package:loliexpress_erp/services/expense_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic>? payment;
  String? categoryLabel;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        detectSessionInUri: false,
        autoRefreshToken: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((request) async {
        switch (request.url.path) {
          case '/rest/v1/expenses':
            return http.Response('[]', 200,
                request: request,
                headers: {'content-type': 'application/json'});
          case '/rest/v1/expense_categories':
            return http.Response(
                jsonEncode([
                  {'id': 'travel', 'label': 'Transport'},
                  if (categoryLabel != null)
                    {'id': 'new-category', 'label': categoryLabel},
                ]),
                200,
                request: request,
                headers: {'content-type': 'application/json'});
          case '/rest/v1/rpc/create_expense_category':
            categoryLabel =
                (jsonDecode(request.body) as Map)['p_label'] as String;
            return http.Response('"new-category"', 200,
                request: request,
                headers: {'content-type': 'application/json'});
          case '/rest/v1/rpc/list_expense_payment_accounts':
            return http.Response(
                jsonEncode([
                  {
                    'kind': 'cash',
                    'id': 'cdf-account',
                    'name': 'Caisse locale',
                    'currency': 'CDF',
                    'balance': 1000000,
                    'rate': 2300,
                    'payment_amount': 460000
                  },
                ]),
                200,
                request: request,
                headers: {'content-type': 'application/json'});
          case '/rest/v1/rpc/pay_expense_from_account':
            payment = jsonDecode(request.body) as Map<String, dynamic>;
            return http.Response('', 204, request: request);
          default:
            throw StateError(request.url.path);
        }
      }),
    );
  });

  tearDownAll(() => Supabase.instance.dispose());

  testWidgets('an USD expense can be paid from the only available CDF account',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => TextButton(
                  onPressed: () => showDialog<bool>(
                    context: context,
                    builder: (_) => ExpensePaymentDialog(
                        expenseId: 'expense',
                        amount: 200,
                        currency: 'USD',
                        service: ExpenseService.instance),
                  ),
                  child: const Text('Ouvrir le paiement'),
                )),
      ),
    ));
    await tester.tap(find.text('Ouvrir le paiement'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Caisse locale · CDF').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Taux vendeur'), findsOneWidget);
    expect(find.textContaining(RegExp(r'460\s?000 CDF')), findsOneWidget);
    await tester.tap(find.text('Confirmer le paiement'));
    await tester.pumpAndSettle();
    expect(payment, {
      'p_expense_id': 'expense',
      'p_kind': 'cash',
      'p_account_id': 'cdf-account',
      'p_payment_currency': 'CDF',
      'p_expected_rate': 2300,
      'p_expected_amount': 460000,
    });
  });
  testWidgets(
      'creating a category selects it and the submit button stays above the keyboard',
      (tester) async {
    RoleService.instance.setRole('manager', permissions: {
      'finance.expenses.request',
      'categories.create',
    });
    addTearDown(() => RoleService.instance.setRole(null));
    await tester.binding.setSurfaceSize(const Size(360, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final keyboard = ValueNotifier<double>(0);
    addTearDown(keyboard.dispose);
    await tester.pumpWidget(Sizer(
        builder: (_, __, ___) => MaterialApp(
              builder: (context, child) => ValueListenableBuilder<double>(
                valueListenable: keyboard,
                builder: (context, inset, _) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    viewInsets: EdgeInsets.only(bottom: inset),
                    viewPadding: const EdgeInsets.only(bottom: 32),
                  ),
                  child: child!,
                ),
              ),
              home: const ExpensesScreen(),
            )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nouvelle dépense'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Créer une catégorie'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Nom de la catégorie'), 'Réparation');
    await tester.tap(find.text('Créer'));
    await tester.pumpAndSettle();
    expect(categoryLabel, 'Réparation');
    expect(find.text('Réparation'), findsOneWidget);
    keyboard.value = 220;
    await tester.pumpAndSettle();
    final submit = find.text('Soumettre la demande');
    expect(tester.getBottomLeft(submit).dy, lessThan(520 - 220 - 32));
    expect(submit.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
