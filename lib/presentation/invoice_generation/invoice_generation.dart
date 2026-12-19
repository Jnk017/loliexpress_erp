import '../cash_sessions/cash_sessions.dart';
import '../restaurant/restaurant_invoice_list.dart';
import '../../widgets/cash_count_grid.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show rootBundle;
import '../../widgets/treasury_account_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/app_export.dart';
import '../../core/request_id.dart';
import '../../models/invoice_payment_settings.dart';
import '../../services/customer_service.dart';
import '../../services/role_service.dart';
import '../customer_management/customer_form.dart';
import '../../services/company_settings_service.dart';
import '../../services/order_service.dart';
import '../../services/product_service.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/quick_currency_converter_widget.dart';
import './widgets/invoice_actions_menu.dart';
import './widgets/invoice_details_widget.dart';
import './widgets/invoice_header_widget.dart';
import './widgets/invoice_summary_widget.dart';
import './widgets/line_items_widget.dart';
import './widgets/notes_widget.dart';

class InvoiceGeneration extends StatefulWidget {
  const InvoiceGeneration({super.key, this.paymentInvoiceId});

  final String? paymentInvoiceId;

  @override
  State<InvoiceGeneration> createState() => _InvoiceGenerationState();
}

class _InvoiceGenerationState extends State<InvoiceGeneration>
    with SingleTickerProviderStateMixin {
  late final _actionFade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: 1,
  );
  late final _formOpacity = Tween(begin: 0.84, end: 1.0).animate(
    _actionFade.drive(CurveTween(curve: Curves.easeOut)),
  );

  Future<void> _runInvoiceAction(Future<void> Function() action) async {
    if (_isProcessing) return;
    await action();
    if (mounted && !MediaQuery.disableAnimationsOf(context)) {
      _actionFade.forward(from: 0);
    }
  }

  // Controllers
  final TextEditingController _termsController = TextEditingController();
  final TextEditingController _notesController = TextEditingController();
  final TextEditingController _deliveryFeeController = TextEditingController();

  // Invoice Data
  String _invoiceNumber = '';
  String? _draftId;
  final _manualRequestId = newRequestId();
  Map<String, dynamic>? _pendingManualRequest;
  Map<String, dynamic>? _issuedManual;
  bool get _canIssueManual =>
      RoleService.instance.hasPermission('invoices.issue_order') ||
      RoleService.instance.hasPermission('invoices.manage') ||
      _canIssueInvoice;
  Map<String, dynamic>? _selectedCustomerData;
  DateTime _issueDate = DateTime.now();
  InvoicePaymentSettings? _paymentSettings;
  bool _paymentSettingsFailed = false;
  String _paymentMode = 'term';
  DateTime? _deliveryDate;
  String? get _paymentCondition => switch (_paymentMode) {
        'cash' => 'Comptant',
        'delivery' => 'Cash à la livraison',
        _ => null,
      };
  DateTime get _dueDate => switch (_paymentMode) {
        'cash' => _issueDate,
        'delivery' => _deliveryDate ?? _issueDate,
        _ => DateTime(
            _issueDate.year, _issueDate.month, _issueDate.day + _paymentDays),
      };
  String _currency = 'CDF';
  bool _currencyChosen = false;
  String _paymentMethod = 'Virement bancaire';
  int _paymentDays = 30;
  final List<Map<String, dynamic>> _lineItems = [];
  bool _isProcessing = false;
  bool _homeDelivery = false;
  bool _canIssueInvoice = false;
  bool _canCreditDeliveryFee = false;
  bool _cashPaymentAllowed = false;
  bool get _siteCashier => RoleService.instance.usesCashierDashboard;

  Future<void> _loadCashPaymentAccess() async {
    if (!_siteCashier) return;
    final open = await CashSessions.canOperate();
    if (mounted) setState(() => _cashPaymentAllowed = open);
  }

  Future<void>? _invoiceSources;
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _products = [];

  @override
  void initState() {
    super.initState();
    _generateInvoiceNumber();
    _loadDefaultInvoiceCurrency();
    _loadInvoicePaymentSettings();
    _loadCashPaymentAccess();
    _loadInvoicePermissions().then((_) {
      if (mounted && widget.paymentInvoiceId != null) {
        if (_canIssueInvoice) {
          _recordInvoicePayment();
        } else {
          _showErrorSnackBar('Encaissement indisponible pour ce compte.');
        }
      }
    });
  }

  Future<void> _loadInvoicePaymentSettings() async {
    setState(() => _paymentSettingsFailed = false);
    try {
      final settings =
          await const CompanySettingsService().loadInvoicePaymentSettings();
      if (!mounted) return;
      setState(() {
        _paymentSettings = settings;
        _paymentMode = settings.defaultMode;
        _paymentDays = settings.defaultDays;
        _termsController.text = settings.terms[_paymentMode] ?? '';
      });
    } catch (_) {
      if (mounted) setState(() => _paymentSettingsFailed = true);
    }
  }

  Future<void> _loadDefaultInvoiceCurrency() async {
    try {
      final settings =
          await const CompanySettingsService().loadDocumentDefaults();
      if (mounted && !_currencyChosen && _lineItems.isEmpty) {
        setState(() => _currency = settings['default_currency'] as String);
      }
    } catch (_) {
      // Access and network errors do not overwrite the current selection.
    }
  }

  Future<void> _loadInvoicePermissions() async {
    final client = Supabase.instance.client;
    final userId = client.auth.currentUser?.id;
    if (userId == null) return;
    try {
      final profile = await client
          .from('user_profiles')
          .select('role,is_active,must_change_password')
          .eq('id', userId)
          .maybeSingle();
      if (!mounted || profile == null) return;
      setState(() {
        final active = profile['is_active'] == true &&
            profile['must_change_password'] == false;
        _canIssueInvoice =
            active && const ['admin', 'comptable'].contains(profile['role']);
        _canCreditDeliveryFee = active && profile['role'] == 'admin';
      });
    } catch (_) {
      // The issuance action stays unavailable when permissions cannot be read.
    }
  }

  Future<void> _recordInvoicePayment() async {
    if (_isProcessing) return;
    final client = Supabase.instance.client;
    setState(() => _isProcessing = true);
    try {
      if (_siteCashier && !await CashSessions.canOperate()) {
        if (mounted) {
          setState(() => _cashPaymentAllowed = false);
          _showErrorSnackBar(
              'Une ouverture de caisse approuvée est nécessaire pour encaisser.');
        }
        return;
      }
      if (!mounted) return;
      final balances = client
          .from('invoice_open_balances')
          .select('invoice_id,currency,outstanding_amount');
      final invoiceId = widget.paymentInvoiceId;
      final invoices = invoiceId == null
          ? await balances.order('due_date').limit(100)
          : await balances.eq('invoice_id', invoiceId);
      final ids =
          invoices.map((invoice) => invoice['invoice_id'] as String).toList();
      if (!mounted) return;
      if (ids.isEmpty) {
        _showErrorSnackBar('Aucune facture ouverte à encaisser.');
        return;
      }
      final invoiceDetails = await client
          .from('invoices')
          .select('id,invoice_number')
          .inFilter('id', ids);
      final numbers = {
        for (final row in invoiceDetails) row['id']: row['invoice_number']
      };
      if (!mounted) return;
      final invoice = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Facture à encaisser'),
          children: [
            for (final invoice in invoices)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, invoice),
                child: Text("${numbers[invoice['invoice_id']]} · "
                    "${invoice['outstanding_amount']} ${invoice['currency']}"),
              ),
          ],
        ),
      );
      if (!mounted || invoice == null) return;
      var amountText = '';
      final counts = <int, int>{};
      var reference = '';
      final account = await pickTreasuryAccount(
          context, invoice['currency'] as String,
          incoming: true,
          includeMobileMoney: true,
          document: (kind: 'invoice', id: invoice['invoice_id'] as String));
      if (!mounted || account == null) return;
      final cash = account.kind == 'cash';
      final requestId = newRequestId();
      var busy = false;
      String? error;
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => StatefulBuilder(
          builder: (dialogContext, updateDialog) => PopScope(
            canPop: !busy,
            child: AlertDialog(
              title: const Text('Encaissement client'),
              content: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(
                    enabled: !busy,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                        labelText: 'Montant (${invoice['currency']})'),
                    onChanged: (value) =>
                        amountText = value.trim().replaceAll(',', '.'),
                  ),
                  TextField(
                    enabled: !busy,
                    decoration: const InputDecoration(
                        labelText: 'Référence du paiement'),
                    onChanged: (value) => reference = value.trim(),
                  ),
                  if (cash)
                    CashCountGrid(
                      currency: invoice['currency'] as String,
                      counts: counts,
                      enabled: !busy,
                      onChanged: (denomination, count) =>
                          updateDialog(() => counts[denomination] = count),
                    ),
                  if (error != null) Text(error!),
                ]),
              ),
              actions: [
                TextButton(
                    onPressed: busy ? null : () => Navigator.pop(dialogContext),
                    child: const Text('Fermer')),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final amount = RegExp(r'^\d{1,10}(\.\d{1,2})?$')
                                  .hasMatch(amountText)
                              ? double.tryParse(amountText)
                              : null;
                          if (amount == null ||
                              amount <= 0 ||
                              reference.isEmpty ||
                              reference.length > 100) {
                            updateDialog(() =>
                                error = 'Vérifiez le montant et la référence.');
                            return;
                          }
                          if (cash &&
                              CashCountGrid.total(counts) !=
                                  (amount * 100).round()) {
                            updateDialog(() => error =
                                'Le billetage doit correspondre au montant encaissé.');
                            return;
                          }
                          updateDialog(() {
                            busy = true;
                            error = null;
                          });
                          try {
                            await client.rpc(
                                cash
                                    ? 'receive_invoice_payment_with_notes'
                                    : 'receive_invoice_payment',
                                params: {
                                  if (cash)
                                    'p_received_notes':
                                        CashCountGrid.payload(counts),
                                  'p_invoice_id': invoice['invoice_id'],
                                  'p_amount': amount,
                                  'p_currency': invoice['currency'],
                                  'p_reference': reference,
                                  'p_kind': account.kind,
                                  'p_account_id': account.id,
                                  'p_method': account.method,
                                  'p_request_id': requestId,
                                });
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext, true);
                            }
                          } catch (_) {
                            if (dialogContext.mounted) {
                              updateDialog(() {
                                busy = false;
                                error =
                                    'Paiement non confirmé. Vérifiez le solde ou réessayez avec la même référence.';
                              });
                            }
                          }
                        },
                  child: const Text('Enregistrer le paiement'),
                ),
              ],
            ),
          ),
        ),
      );
      if (mounted && saved == true) {
        _showSuccessSnackBar('Encaissement enregistré.');
        if (widget.paymentInvoiceId != null) Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        _showErrorSnackBar('Les factures à encaisser sont indisponibles.');
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _creditReturnedItem() async {
    if (_isProcessing) return;
    final client = Supabase.instance.client;
    setState(() => _isProcessing = true);
    try {
      final inspections = await client
          .from('customer_return_inspections')
          .select(
              'id,sellable_quantity,order_items(products(name),sales_orders(order_number))')
          .gt('sellable_quantity', 0)
          .order('inspected_at', ascending: false)
          .limit(100);
      if (!mounted) return;
      if (inspections.isEmpty) {
        _showErrorSnackBar('Aucun retour avec des unités revendables.');
        return;
      }
      final selection = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Retour contrôlé à créditer'),
          children: [
            for (final inspection in inspections)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, inspection),
                child: Text(
                  "${inspection['order_items']?['sales_orders']?['order_number'] ?? 'Commande'} · "
                  "${inspection['order_items']?['products']?['name'] ?? 'Article'} · "
                  "${inspection['sellable_quantity']} revendable(s)",
                ),
              ),
          ],
        ),
      );
      if (!mounted || selection == null) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Accorder l’avoir article ?'),
          content: Text(
            "L’avoir couvrira ${selection['sellable_quantity']} unité(s) revendable(s), au prix net facturé.",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Accorder l’avoir'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      await client.rpc('record_return_item_credit', params: {
        'p_inspection_id': selection['id'],
      });
      if (mounted) _showSuccessSnackBar('Avoir article enregistré.');
    } catch (_) {
      if (mounted) {
        _showErrorSnackBar(
            'Avoir indisponible. Vérifiez la facture et le retour.');
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _creditDeliveryFee() async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    final client = Supabase.instance.client;
    try {
      final invoices = (await client
              .from('invoices')
              .select(
                  'id,invoice_number,currency,delivery_fee,delivery_fee_credited')
              .eq('home_delivery', true)
              .gt('delivery_fee', 0)
              .order('created_at', ascending: false)
              .limit(100))
          .where((invoice) =>
              (invoice['delivery_fee'] as num) >
              (invoice['delivery_fee_credited'] as num))
          .toList();
      if (!mounted) return;
      if (invoices.isEmpty) {
        _showErrorSnackBar('Aucun frais de livraison à créditer.');
        return;
      }
      final invoice = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Facture avec frais de livraison'),
          children: [
            for (final invoice in invoices)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, invoice),
                child: Text(
                    '${invoice['invoice_number']} · ${invoice['currency']}'),
              ),
          ],
        ),
      );
      if (!mounted || invoice == null) return;
      final maximum = ((invoice['delivery_fee'] as num) -
              (invoice['delivery_fee_credited'] as num))
          .toDouble();
      final requestId = newRequestId();
      var amountText = '';
      var reason = '';
      var pending = false;
      var submitted = false;
      String? error;
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => StatefulBuilder(
          builder: (dialogContext, updateDialog) => PopScope(
            canPop: !pending,
            child: AlertDialog(
              title: const Text('Accorder un avoir sur la livraison'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                        'Maximum : ${_formatCurrency(maximum)} ${invoice['currency']}'),
                    TextField(
                      enabled: !pending && !submitted,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'Montant de l’avoir'),
                      onChanged: (value) => amountText = value,
                    ),
                    TextField(
                      enabled: !pending && !submitted,
                      decoration: const InputDecoration(labelText: 'Motif'),
                      onChanged: (value) => reason = value,
                    ),
                    if (error != null) Text(error!),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed:
                      pending ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Fermer'),
                ),
                FilledButton(
                  onPressed: pending
                      ? null
                      : () async {
                          final normalized =
                              amountText.trim().replaceAll(',', '.');
                          final amount = RegExp(r'^\d{1,10}(\.\d{1,2})?$')
                                  .hasMatch(normalized)
                              ? double.tryParse(normalized)
                              : null;
                          if (amount == null ||
                              amount <= 0 ||
                              amount > maximum ||
                              reason.trim().isEmpty) {
                            updateDialog(() => error =
                                'Saisissez un montant valide et un motif.');
                            return;
                          }
                          updateDialog(() {
                            pending = true;
                            submitted = true;
                            error = null;
                          });
                          try {
                            await client
                                .rpc('record_delivery_fee_credit', params: {
                              'p_invoice_id': invoice['id'],
                              'p_amount': amount,
                              'p_reason': reason.trim(),
                              'p_request_id': requestId,
                            });
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext, true);
                            }
                          } catch (_) {
                            if (dialogContext.mounted) {
                              updateDialog(() {
                                pending = false;
                                error =
                                    'Avoir non confirmé. Réessayez ou vérifiez la facture.';
                              });
                            }
                          }
                        },
                  child: Text(submitted ? 'Réessayer' : 'Accorder l’avoir'),
                ),
              ],
            ),
          ),
        ),
      );
      if (mounted && saved == true) {
        _showSuccessSnackBar('Avoir de livraison enregistré.');
      }
    } catch (_) {
      if (mounted) {
        _showErrorSnackBar('Les factures avec livraison sont indisponibles.');
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _issueFromOrder() async {
    if (_isProcessing || !_validateDeliveryFee()) return;
    if (_paymentSettings == null) {
      _showErrorSnackBar(
          'Chargez les conditions de paiement avant de facturer.');
      return;
    }
    final dueDate = _dueDate;
    final homeDelivery = _homeDelivery;
    final fee = _readDeliveryFee()!;
    setState(() => _isProcessing = true);
    try {
      final orders = await OrderService.instance.getOrdersToInvoice();
      if (!mounted) return;
      if (orders.isEmpty) {
        _showErrorSnackBar(
            'Aucune commande confirmée et non facturée sur vos entrepôts.');
        return;
      }
      final order = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Commande à facturer'),
          children: [
            for (final order in orders)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, order),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(order['order_number'].toString()),
                  subtitle: Text([
                    if ((order['customers'] as Map?)?['company_name']
                        case final String name)
                      name,
                    order['currency'].toString(),
                  ].join(' · ')),
                ),
              ),
          ],
        ),
      );
      if (!mounted || order == null) return;
      final currency = order['currency'] as String;
      if (fee > 0 && currency != _currency) {
        _showErrorSnackBar(
            'Saisissez les frais dans la devise de la commande.');
        return;
      }
      final subtotal = (order['subtotal'] as num).toDouble();
      final discount = (order['discount_amount'] as num?)?.toDouble() ?? 0;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Confirmer l’émission'),
          content: Text(
              'Total TTC : ${_formatCurrency(subtotal - discount + fee)} $currency'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Émettre la facture'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      final orderDetails =
          await OrderService.instance.getOrderById(order['id'] as String);
      if (!mounted || orderDetails == null) return;
      final invoice = await OrderService.instance.issueInvoice(
        orderId: order['id'] as String,
        dueDate: dueDate,
        homeDelivery: homeDelivery,
        deliveryFee: fee,
        paymentMode: _paymentMode,
        paymentDays: _paymentMode == 'term' ? _paymentDays : 0,
      );
      if (!mounted) return;
      final action = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Facture ${invoice['invoice_number']} émise'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Fermer'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'pdf'),
              child: const Text('PDF'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'share'),
              child: const Text('Partager'),
            ),
          ],
        ),
      );
      if (!mounted || action == null) return;
      final filename = '${invoice['invoice_number']}.pdf';
      try {
        final bytes = await _buildInvoicePdf(
            issuedInvoice: invoice, issuedOrder: orderDetails);
        if (action == 'pdf') {
          if (mounted) await _previewInvoicePdf(filename, bytes);
        } else {
          await SharePlus.instance.share(ShareParams(files: [
            XFile.fromData(bytes, name: filename, mimeType: 'application/pdf'),
          ]));
        }
      } catch (_) {
        if (mounted) {
          _showErrorSnackBar('Facture émise. Le PDF n’a pas pu être ouvert.');
        }
      }
    } on PostgrestException catch (error) {
      if (mounted) {
        _showErrorSnackBar(error.message.contains('Schedule the delivery')
            ? 'Planifiez la livraison avant d’émettre une facture payable à la livraison.'
            : 'La facture n’a pas pu être émise.');
      }
    } catch (_) {
      if (mounted) _showErrorSnackBar('La facture n’a pas pu être émise.');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  void dispose() {
    _actionFade.dispose();
    _termsController.dispose();
    _notesController.dispose();
    _deliveryFeeController.dispose();
    super.dispose();
  }

  void _generateInvoiceNumber() {
    final now = DateTime.now();
    final year = now.year.toString().substring(2);
    final month = now.month.toString().padLeft(2, '0');
    final random =
        (now.millisecondsSinceEpoch % 10000).toString().padLeft(4, '0');
    setState(() {
      _invoiceNumber = 'INV-$year$month-$random';
    });
  }

  Future<void> _loadInvoiceSources() async {
    final results = await Future.wait([
      CustomerService.instance.getCustomers(limit: 1000),
      ProductService.instance.getProducts(limit: 1000, activeOnly: true),
    ]);
    if (!mounted) return;
    setState(() {
      _customers = [
        ...results[0].map(_mapCustomer),
        for (final item in _customers)
          if (!results[0].any((row) => row['id'] == item['id'])) item,
      ];
      _products = (results[1]).map((product) {
        return {
          'id': product['id'],
          'name': product['name'] ?? 'Produit inconnu',
          'unitPrice': (product['unit_price'] as num?)?.toDouble() ?? 0,
          'taxRate': 0.0,
          'currency': product['currency'] ?? 'CDF',
          'sku': product['sku'],
          'baseUnit': product['unit_of_measure'] ?? 'pièce',
          'packaging': product['inventory_packaging'],
        };
      }).toList();
    });
  }

  double _calculateSubtotal() {
    return _lineItems.fold(0.0, (sum, item) {
      final quantity = item['quantity'] as int;
      final unitPrice = item['unitPrice'] as double;
      return sum +
          ((item['lineTotal'] as num?)?.toDouble() ?? quantity * unitPrice);
    });
  }

  double _calculateTax() => 0;

  double? _readDeliveryFee() {
    if (!_homeDelivery) return 0;
    final text = _deliveryFeeController.text.trim().replaceAll(',', '.');
    if (text.isEmpty) return 0;
    if (!RegExp(r'^\d{1,10}(\.\d{1,2})?$').hasMatch(text)) return null;
    return double.tryParse(text);
  }

  bool _validateDeliveryFee() {
    if (_readDeliveryFee() != null) return true;
    _showErrorSnackBar('Saisissez des frais de livraison valides.');
    return false;
  }

  double _calculateTotal() {
    return _calculateSubtotal() + (_readDeliveryFee() ?? 0);
  }

  Future<bool> _ensureInvoiceSources() async {
    try {
      await (_invoiceSources ??= _loadInvoiceSources());
      return mounted;
    } catch (_) {
      _invoiceSources = null;
      if (mounted) {
        _showErrorSnackBar('Les références de facturation sont indisponibles.');
      }
      return false;
    }
  }

  Map<String, dynamic> _mapCustomer(Map<String, dynamic> customer) => {
        'id': customer['id'],
        'name': customer['company_name'] ?? 'Client inconnu',
        'email': customer['email'] ?? '',
        'phone': customer['phone'] ?? '',
        'address': customer['address'] ?? '',
      };

  Future<void> _newCustomer() async {
    final saved = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const FractionallySizedBox(
        heightFactor: .88,
        child: CustomerForm(quickCreate: true, forInvoice: true),
      ),
    );
    if (!mounted || saved == null) return;
    final customer = _mapCustomer(saved);
    setState(() => _customers.add(customer));
    await _applyCustomer(customer);
  }

  Future<void> _applyCustomer(Map<String, dynamic> customer) async {
    if (_lineItems.isNotEmpty &&
        _canIssueManual &&
        !await _reprice(customer['id'] as String, _currency)) {
      return;
    }
    if (mounted) setState(() => _selectedCustomerData = customer);
  }

  Future<void> _selectCustomer() async {
    if (!await _ensureInvoiceSources() || !mounted) return;
    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _buildCustomerSelector(),
    );
    if (mounted && selected != null) await _applyCustomer(selected);
  }

  Widget _buildCustomerSelector() {
    final theme = Theme.of(context);

    return Container(
      height: 70.h,
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          Container(
            padding: EdgeInsets.all(4.w),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: theme.colorScheme.outline.withValues(alpha: 0.2),
                ),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                    child: Text(
                  'Sélectionner un client',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                )),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: CustomIconWidget(
                    iconName: 'close',
                    color: theme.colorScheme.onSurface,
                    size: 24,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: EdgeInsets.all(4.w),
              itemCount: _customers.length,
              separatorBuilder: (context, index) => SizedBox(height: 2.h),
              itemBuilder: (context, index) {
                final customer = _customers[index];
                return InkWell(
                  onTap: () => Navigator.pop(context, customer),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: EdgeInsets.all(4.w),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: theme.colorScheme.outline.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          customer['name'] as String,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 1.h),
                        Row(
                          children: [
                            CustomIconWidget(
                              iconName: 'email',
                              color: theme.colorScheme.onSurfaceVariant,
                              size: 16,
                            ),
                            SizedBox(width: 2.w),
                            Expanded(
                              child: Text(
                                customer['email'] as String,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 0.5.h),
                        Row(
                          children: [
                            CustomIconWidget(
                              iconName: 'phone',
                              color: theme.colorScheme.onSurfaceVariant,
                              size: 16,
                            ),
                            SizedBox(width: 2.w),
                            Text(
                              customer['phone'] as String,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _selectDate(bool isIssueDate) async {
    final selectedDate = await showDatePicker(
      context: context,
      initialDate: isIssueDate ? _issueDate : _dueDate,
      firstDate: isIssueDate ? DateTime(2020) : DateUtils.dateOnly(_issueDate),
      lastDate: isIssueDate ? DateTime.now() : DateTime(2030, 12, 31),
    );
    if (!mounted || selectedDate == null) return;
    setState(() {
      if (isIssueDate) {
        _issueDate = selectedDate;
        if (_deliveryDate?.isBefore(_issueDate) ?? false) _deliveryDate = null;
      } else {
        _deliveryDate = selectedDate;
      }
    });
  }

  Future<void> _selectCurrency() async {
    final currencies = ['CDF', 'USD'];
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => _buildOptionSelector(
        title: 'Sélectionner la devise',
        options: currencies,
      ),
    );

    if (!mounted || selected == null || selected == _currency) return;
    final customer = _selectedCustomerData?['id'] as String?;
    if (_lineItems.isNotEmpty &&
        _canIssueManual &&
        customer != null &&
        !await _reprice(customer, selected)) {
      return;
    }
    if (mounted) {
      setState(() {
        _currencyChosen = true;
        _currency = selected;
      });
    }
  }

  Future<void> _selectPaymentMethod() async {
    final methods = [
      'Virement bancaire',
      'Chèque',
      'Espèces',
      'Mobile Money',
      'Carte bancaire',
    ];
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => _buildOptionSelector(
        title: 'Mode de paiement',
        options: methods,
      ),
    );

    if (selected != null) {
      setState(() => _paymentMethod = selected);
    }
  }

  void _setPaymentMode(String mode) => setState(() {
        _paymentMode = mode;
        _termsController.text = _paymentSettings?.terms[mode] ?? '';
      });

  Widget _buildOptionSelector<T>({
    required String title,
    required List<String> options,
    List<T>? values,
  }) {
    final theme = Theme.of(context);

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: EdgeInsets.all(4.w),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: theme.colorScheme.outline.withValues(alpha: 0.2),
                  ),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: CustomIconWidget(
                      iconName: 'close',
                      color: theme.colorScheme.onSurface,
                      size: 24,
                    ),
                  ),
                ],
              ),
            ),
            ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.all(4.w),
              itemCount: options.length,
              itemBuilder: (context, index) {
                return ListTile(
                  title: Text(options[index]),
                  onTap: () => Navigator.pop(
                    context,
                    values != null ? values[index] : options[index],
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _lineRequest(Map<String, dynamic> item) => {
        'product_id': item['productId'],
        'quantity': item['quantity'],
        'unit': item['unit'],
      };

  Future<List<Map<String, dynamic>>> _quote(String customer, String currency,
      List<Map<String, dynamic>> items) async {
    final response = await Supabase.instance.client.rpc(
      'quote_manual_invoice_lines',
      params: {
        'p_customer_id': customer,
        'p_currency': currency,
        'p_items': items.map(_lineRequest).toList(),
      },
    );
    return (response as List)
        .map((row) => <String, dynamic>{
              'productId': row['product_id'],
              'productName': row['product_name'],
              'quantity': row['quantity'],
              'unit': row['unit'],
              'unitPrice': (row['unit_price'] as num).toDouble(),
              'lineTotal': row['line_total'],
              'taxRate': 0.0,
            })
        .toList();
  }

  Future<bool> _reprice(String customer, String currency) async {
    setState(() => _isProcessing = true);
    try {
      final priced = await _quote(customer, currency, _lineItems);
      if (!mounted) return false;
      setState(() => _lineItems
        ..clear()
        ..addAll(priced));
      return true;
    } catch (_) {
      if (mounted) {
        _showErrorSnackBar('Tarifs indisponibles. La saisie est conservée.');
      }
      return false;
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _addProduct() async {
    if (_isProcessing || _pendingManualRequest != null) return;
    if (_selectedCustomerData == null) {
      _showErrorSnackBar(
          'Sélectionnez ou créez un client avant d’ajouter un article.');
      return;
    }
    if (!await _ensureInvoiceSources() || !mounted) return;
    final selected = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _buildProductSelector(),
    );
    if (!mounted || selected == null) return;
    final base = selected['baseUnit'] as String;
    final packaging = selected['packaging'] as Map?;
    final packages = packaging?['base_unit'] == base
        ? (packaging?['packages'] as Map?)
        : null;
    final units = <String, int>{
      base: 1,
      if (packages != null)
        for (final entry in packages.entries)
          if (entry.key is String &&
              entry.value is int &&
              (entry.value as int) > 0)
            entry.key as String: entry.value as int,
    };
    final choice = await _showQuantityDialog(units.keys.toList());
    if (!mounted || choice == null) return;
    final item = <String, dynamic>{
      'productId': selected['id'],
      'productName': selected['name'],
      'quantity': choice.quantity,
      'unit': choice.unit,
      'unitPrice': (selected['unitPrice'] as double) * units[choice.unit]!,
      'taxRate': 0.0,
    };
    if (_canIssueManual) {
      setState(() => _isProcessing = true);
      try {
        final priced = await _quote(
            _selectedCustomerData!['id'] as String, _currency, [item]);
        if (mounted) setState(() => _lineItems.add(priced.single));
      } catch (_) {
        if (mounted) {
          _showErrorSnackBar('Le tarif de cet article est indisponible.');
        }
      } finally {
        if (mounted) setState(() => _isProcessing = false);
      }
    } else {
      setState(() => _lineItems.add(item));
    }
  }

  Widget _buildProductSelector() {
    final theme = Theme.of(context);

    var query = '';
    return StatefulBuilder(builder: (context, update) {
      final results = _products
          .where((product) => '${product['name']} ${product['sku'] ?? ''}'
              .toLowerCase()
              .contains(query))
          .toList();
      return Container(
        height: 70.h,
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            Container(
              padding: EdgeInsets.all(4.w),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: theme.colorScheme.outline.withValues(alpha: 0.2),
                  ),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                      child: Text(
                    'Ajouter un produit',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  )),
                  Row(
                    children: [
                      IconButton(
                        onPressed: () {
                          Navigator.pop(context);
                          Navigator.pushNamed(context, '/barcode-scanner');
                        },
                        icon: CustomIconWidget(
                          iconName: 'qr_code_scanner',
                          color: theme.colorScheme.primary,
                          size: 24,
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: CustomIconWidget(
                          iconName: 'close',
                          color: theme.colorScheme.onSurface,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                decoration: const InputDecoration(
                  labelText: 'Rechercher un produit',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (value) =>
                    update(() => query = value.trim().toLowerCase()),
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: EdgeInsets.all(4.w),
                itemCount: results.length,
                separatorBuilder: (context, index) => SizedBox(height: 2.h),
                itemBuilder: (context, index) {
                  final product = results[index];
                  return InkWell(
                    onTap: () => Navigator.pop(context, product),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: EdgeInsets.all(4.w),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color:
                              theme.colorScheme.outline.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  product['name'] as String,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(height: 0.5.h),
                                Text(
                                  product['sku'] as String? ?? 'Catalogue',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            "${_formatCurrency(product['unitPrice'] as double)} ${product['currency']}",
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    });
  }

  Future<({String unit, int quantity})?> _showQuantityDialog(List<String> units,
      {int initial = 1}) async {
    var unit = units.first;
    var quantity = initial;
    return showDialog<({String unit, int quantity})>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        return AlertDialog(
          title: const Text('Quantité et conditionnement'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: unit,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Conditionnement'),
                items: [
                  for (final option in units)
                    DropdownMenuItem(value: option, child: Text(option)),
                ],
                onChanged: (value) {
                  if (value != null) update(() => unit = value);
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: '$initial',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Quantité'),
                onChanged: (value) =>
                    update(() => quantity = int.tryParse(value) ?? 0),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: quantity < 1 || quantity > 100000
                  ? null
                  : () =>
                      Navigator.pop(context, (unit: unit, quantity: quantity)),
              child: const Text('Confirmer'),
            ),
          ],
        );
      }),
    );
  }

  Future<void> _editLineItem(int index) async {
    final item = _lineItems[index];
    final choice = await _showQuantityDialog([item['unit'] as String],
        initial: item['quantity'] as int);
    if (mounted && choice != null) {
      setState(() => item['quantity'] = choice.quantity);
    }
  }

  void _removeLineItem(int index) {
    setState(() {
      _lineItems.removeAt(index);
    });
  }

  Future<void> _saveDraft() async {
    if (_isProcessing) return;
    if (!_validateDeliveryFee()) return;
    final customerId = _selectedCustomerData?['id'] as String?;
    if (customerId == null) {
      _showErrorSnackBar('Veuillez sélectionner un client');
      return;
    }

    if (_lineItems.isEmpty) {
      _showErrorSnackBar('Veuillez ajouter au moins un article');
      return;
    }

    setState(() => _isProcessing = true);
    try {
      final result =
          await Supabase.instance.client.rpc('save_invoice_draft', params: {
        'p_draft_id': _draftId,
        'p_customer_id': customerId,
        'p_currency': _currency,
        'p_payload': {
          'issue_date': _issueDate.toIso8601String(),
          'due_date': _dueDate.toIso8601String(),
          'payment_method': _paymentMethod,
          'payment_days': _paymentDays,
          'terms': _termsController.text,
          'notes': _notesController.text,
          'home_delivery': _homeDelivery,
          'delivery_fee': _readDeliveryFee(),
          'items': _lineItems
              .map((item) => Map<String, dynamic>.from(item))
              .toList(),
        },
      });
      if (result is! String) {
        throw const FormatException('Identifiant de brouillon invalide');
      }
      if (!mounted) return;
      _draftId = result;
      _showSuccessSnackBar('Brouillon enregistré avec succès');
    } catch (_) {
      if (mounted) {
        _showErrorSnackBar('Le brouillon n’a pas pu être enregistré');
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  DateTime _invoicePdfDate(String timestamp, bool manual) {
    final date = DateTime.parse(timestamp);
    return manual ? date.toUtc().add(const Duration(hours: 1)) : date.toLocal();
  }

  Future<Uint8List> _buildInvoicePdf({
    Map<String, dynamic>? issuedInvoice,
    Map<String, dynamic>? issuedOrder,
    Map<String, dynamic>? manual,
  }) async {
    final storedPresentation = issuedInvoice?['company_presentation'];
    final presentation = storedPresentation is Map
        ? Map<String, dynamic>.from(storedPresentation)
        : await const CompanySettingsService().loadDocumentDefaults();
    final currency = issuedInvoice?['currency'] as String? ?? _currency;
    final invoiceNumber =
        issuedInvoice?['invoice_number'] as String? ?? _invoiceNumber;
    final issueDate = issuedInvoice == null
        ? _issueDate
        : _invoicePdfDate(
            issuedInvoice['invoice_date'] as String, manual != null);
    final dueDate = issuedInvoice == null
        ? _dueDate
        : _invoicePdfDate(issuedInvoice['due_date'] as String, manual != null);
    final orderCustomer = issuedOrder?['customers'] as Map?;
    final customer = issuedOrder == null
        ? _selectedCustomerData!
        : {
            'name': orderCustomer?['company_name'] ?? '',
            'address': {
              for (final key in ['address', 'quartier', 'commune', 'city'])
                if (orderCustomer?[key] case final String value)
                  if (value.trim().isNotEmpty) value.trim(),
            }.join(', '),
            'email': orderCustomer?['email'] ?? '',
            'phone': orderCustomer?['phone'] ?? '',
          };
    final items = manual != null
        ? <Map<String, dynamic>>[
            for (final line in manual['lines'] as List)
              <String, dynamic>{
                'productName': "${line['product_name']} · ${line['unit']}",
                'quantity': line['quantity'],
                'unitPrice': (line['unit_price'] as num).toDouble(),
                'taxRate': 0.0,
                'frozenTotal': (line['line_total'] as num).toDouble(),
              },
          ]
        : issuedInvoice == null
            ? _lineItems
            : (await Supabase.instance.client
                    .from('invoice_lines')
                    .select('original_qty,net_unit_price,net_line_total,'
                        'order_items(product_id,sale_unit,base_units_per_sale_unit,sale_stock_unit,discount_percent,products(name))')
                    .eq('invoice_id', issuedInvoice['id'] as String)
                    .order('order_item_id'))
                .map((line) {
                final orderItem = line['order_items'] as Map?;
                final name =
                    (orderItem?['products'] as Map?)?['name'] ?? 'Article';
                final baseQuantity = (line['original_qty'] as num).toInt();
                final factor =
                    (orderItem?['base_units_per_sale_unit'] as num?)?.toInt() ??
                        1;
                final packaged = factor > 0 &&
                    baseQuantity % factor == 0 &&
                    orderItem?['sale_unit'] is String;
                final unit = packaged
                    ? (orderItem?['sale_unit'])
                    : (orderItem?['sale_stock_unit']);
                return <String, dynamic>{
                  'productName': unit == null ? '$name' : '$name · $unit',
                  'quantity': packaged ? baseQuantity ~/ factor : baseQuantity,
                  'discountRate': orderItem?['discount_percent'] as num? ?? 0,
                  'unitPrice': (line['net_unit_price'] as num).toDouble() *
                      (packaged ? factor : 1),
                  'taxRate': 0.0,
                  'frozenTotal': (line['net_line_total'] as num).toDouble(),
                };
              }).toList();
    final subtotal = (issuedInvoice?['subtotal'] as num?)?.toDouble() ??
        _calculateSubtotal();
    final discount =
        (issuedInvoice?['discount_amount'] as num?)?.toDouble() ?? 0.0;
    final fee = (issuedInvoice?['delivery_fee'] as num?)?.toDouble() ??
        _readDeliveryFee() ??
        0.0;
    final totalAmount = (issuedInvoice?['total_amount'] as num?)?.toDouble() ??
        _calculateTotal();
    final homeDelivery =
        issuedInvoice?['home_delivery'] as bool? ?? _homeDelivery;
    final terms = manual?['terms'] as String? ??
        (issuedInvoice?['payment_terms'] as String? ??
            issuedInvoice?['payment_condition'] as String? ??
            _termsController.text);
    final notes = issuedInvoice == null
        ? _notesController.text
        : issuedInvoice['notes'] as String? ?? '';
    final showLineDiscount =
        items.any((line) => (line['discountRate'] as num? ?? 0) > 0);
    Future<pw.Font> loadPdfFont(String path) async {
      final asset = await rootBundle.load(path);
      // The PDF font parser expects a buffer beginning at the font header.
      final bytes = Uint8List.fromList(
        asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
      );
      return pw.Font.ttf(ByteData.sublistView(bytes));
    }

    final fonts = await Future.wait([
      loadPdfFont('assets/fonts/Inter-Regular.ttf'),
      loadPdfFont('assets/fonts/Inter-Bold.ttf'),
    ]);
    final pdf = pw.Document(
        theme: pw.ThemeData.withFont(base: fonts[0], bold: fonts[1]));
    final vat = (issuedInvoice?['tax_amount'] as num?)?.toDouble() ??
        (issuedInvoice == null ? _calculateTax() : 0.0);
    final brand =
        await rootBundle.load('assets/images/loliexpress_brand_logo.png');
    final logo = pw.MemoryImage(
        brand.buffer.asUint8List(brand.offsetInBytes, brand.lengthInBytes));
    const navy = PdfColor.fromInt(0xFF1A1F36);
    const ruby = PdfColor.fromInt(0xFFB01940);
    final exported = _formatDate(DateTime.now());

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        maxPages: 100,
        footer: (page) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Document généré par LoliExpress ERP · $exported',
                style: const pw.TextStyle(fontSize: 8, color: navy)),
            pw.Text('${page.pageNumber} / ${page.pagesCount}',
                style: const pw.TextStyle(fontSize: 8, color: navy)),
          ],
        ),
        build: (pw.Context context) {
          return [
            // Header
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Image(logo, width: 64, height: 64),
                pw.SizedBox(width: 12),
                pw.Expanded(
                    child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      presentation['company_name'] as String? ?? 'LoliExpress',
                      style: pw.TextStyle(
                        fontSize: 19,
                        color: navy,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 8),
                    for (final key in [
                      'company_address',
                      'company_phone',
                      'company_email',
                      'company_website',
                    ])
                      if (presentation[key] case final String value)
                        if (value.trim().isNotEmpty) pw.Text(value),
                    for (final (key, label) in [
                      ('rccm', 'RCCM'),
                      ('tax_identifier', 'NIF'),
                      ('id_nat', 'Id Nat')
                    ])
                      if (presentation[key] case final String value)
                        if (value.trim().isNotEmpty) pw.Text('$label · $value'),
                    pw.Text(
                      (presentation['company_slogan'] as String?)
                                  ?.trim()
                                  .isNotEmpty ==
                              true
                          ? presentation['company_slogan'] as String
                          : 'Grandir ensemble !',
                      style: const pw.TextStyle(color: ruby),
                    ),
                  ],
                )),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      issuedInvoice == null
                          ? 'BROUILLON · ${presentation['pdf_title'] ?? 'FACTURE'}'
                          : presentation['pdf_title'] as String? ?? 'FACTURE',
                      style: pw.TextStyle(
                        fontSize: 20,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 8),
                    pw.Text(invoiceNumber),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 32),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                    child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('Facturé à',
                        style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                    pw.SizedBox(height: 8),
                    for (final key in ['name', 'address', 'email', 'phone'])
                      if (customer[key] case final String value)
                        if (value.trim().isNotEmpty) pw.Text(value),
                  ],
                )),
                pw.SizedBox(width: 16),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('Émise le ${_formatDate(issueDate)}'),
                    pw.Text('Échéance le ${_formatDate(dueDate)}'),
                    if (InvoicePaymentSettings.labels[
                            issuedInvoice?['payment_mode'] ?? _paymentMode]
                        case final String label)
                      pw.Text(label),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 24),
            // Line Items Table
            pw.Table(
              border: pw.TableBorder.all(),
              children: [
                pw.TableRow(
                  decoration: const pw.BoxDecoration(color: navy),
                  children: [
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(8),
                      child: pw.Text('Produit',
                          style: pw.TextStyle(
                              color: PdfColors.white,
                              fontWeight: pw.FontWeight.bold)),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(8),
                      child: pw.Text('Qté',
                          style: pw.TextStyle(
                              color: PdfColors.white,
                              fontWeight: pw.FontWeight.bold)),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(8),
                      child: pw.Text(
                          issuedInvoice == null
                              ? 'Prix unitaire'
                              : 'Prix unitaire net',
                          style: pw.TextStyle(
                              color: PdfColors.white,
                              fontWeight: pw.FontWeight.bold)),
                    ),
                    if (showLineDiscount)
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(8),
                        child: pw.Text('Remise',
                            style: pw.TextStyle(
                                color: PdfColors.white,
                                fontWeight: pw.FontWeight.bold)),
                      ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(8),
                      child: pw.Text('TVA',
                          style: pw.TextStyle(
                              color: PdfColors.white,
                              fontWeight: pw.FontWeight.bold)),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(8),
                      child: pw.Text(
                          issuedInvoice == null ? 'Total' : 'Total net',
                          style: pw.TextStyle(
                              color: PdfColors.white,
                              fontWeight: pw.FontWeight.bold)),
                    ),
                  ],
                ),
                ...items.indexed.map((entry) {
                  final (index, item) = entry;
                  final quantity = item['quantity'] as int;
                  final unitPrice = item['unitPrice'] as double;
                  final taxRate = item['taxRate'] as double;
                  final subtotal = quantity * unitPrice;
                  final tax = subtotal * (taxRate / 100);
                  final total =
                      item['frozenTotal'] as double? ?? subtotal + tax;

                  return pw.TableRow(
                    decoration: pw.BoxDecoration(
                        color:
                            index.isOdd ? PdfColors.grey100 : PdfColors.white),
                    children: [
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(8),
                        child: pw.Text(item['productName'] as String),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(8),
                        child: pw.Text(quantity.toString()),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(8),
                        child: pw.Text(
                            '${_formatCurrency(unitPrice)} $currency',
                            textAlign: pw.TextAlign.right),
                      ),
                      if (showLineDiscount)
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(8),
                          child: pw.Text('${item['discountRate'] ?? 0}%',
                              textAlign: pw.TextAlign.right),
                        ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(8),
                        child: pw.Text('${taxRate.toStringAsFixed(0)}%'),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(8),
                        child: pw.Text('${_formatCurrency(total)} $currency',
                            textAlign: pw.TextAlign.right),
                      ),
                    ],
                  );
                }),
              ],
            ),
            pw.SizedBox(height: 16),
            // Totals
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.end,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                        'Sous-total: ${_formatCurrency(subtotal)} $currency'),
                    pw.Text('TVA: ${_formatCurrency(vat)} $currency'),
                    if (discount > 0)
                      pw.Text('Remise: ${_formatCurrency(discount)} $currency'),
                    if (homeDelivery)
                      pw.Text(
                          'Livraison à domicile: ${_formatCurrency(fee)} $currency'),
                    pw.SizedBox(height: 8),
                    pw.Text(
                      'Total TTC: ${_formatCurrency(totalAmount)} $currency',
                      style: pw.TextStyle(
                        fontSize: 18,
                        color: ruby,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            pw.SizedBox(height: 32),
            // Terms
            if (terms.isNotEmpty) ...[
              pw.Text(
                'Conditions de paiement:',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              ),
              pw.SizedBox(height: 8),
              pw.Text(terms),
              pw.SizedBox(height: 16),
            ],
            // Notes
            if (notes.isNotEmpty) ...[
              pw.Text(
                'Notes:',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              ),
              pw.SizedBox(height: 8),
              pw.Text(notes),
            ],
            if (issuedInvoice?['id'] case final String id) ...[
              pw.SizedBox(height: 16),
              pw.Row(children: [
                pw.BarcodeWidget(
                    barcode: pw.Barcode.qrCode(),
                    data: id,
                    width: 53,
                    height: 53,
                    drawText: false),
                pw.SizedBox(width: 8),
                pw.Text('Référence de vérification ERP · $invoiceNumber',
                    style: const pw.TextStyle(fontSize: 9, color: navy)),
              ]),
            ],
            if (presentation['payment_instructions']
                case final String instructions)
              if (instructions.trim().isNotEmpty) pw.Text(instructions),
            if (presentation['pdf_footer'] is String) ...[
              pw.SizedBox(height: 16),
              pw.Text(presentation['pdf_footer'] as String),
            ],
          ];
        },
      ),
    );

    return pdf.save();
  }

  String _sqlDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  Future<void> _createInvoice() async {
    if (_isProcessing) return;
    if (_issuedManual case final document?) {
      await _offerManualPdf(document);
      return;
    }
    if (!_canIssueManual) return;
    if (!_validateDeliveryFee()) return;
    if (_paymentSettings == null) {
      _showErrorSnackBar(
          'Chargez les conditions de paiement avant de créer la facture.');
      return;
    }
    if (_paymentMode == 'delivery' && _deliveryDate == null) {
      _showErrorSnackBar('Sélectionnez la date de livraison prévue.');
      return;
    }
    final customerId = _selectedCustomerData?['id'] as String?;
    if (customerId == null) {
      _showErrorSnackBar('Veuillez sélectionner un client');
      return;
    }
    if (_lineItems.isEmpty) {
      _showErrorSnackBar('Veuillez ajouter au moins un article');
      return;
    }

    final params = _pendingManualRequest ??
        {
          'p_request_id': _manualRequestId,
          'p_customer_id': customerId,
          'p_currency': _currency,
          'p_payload': {
            'issue_date': _sqlDate(_issueDate),
            'due_date': _sqlDate(_dueDate),
            'payment_mode': _paymentMode,
            'payment_days': _paymentMode == 'term' ? _paymentDays : 0,
            if (_paymentMode == 'delivery')
              'delivery_date': _sqlDate(_deliveryDate!),
            'payment_condition': _paymentCondition,
            'payment_method': _paymentMethod,
            'terms': _termsController.text,
            'notes': _notesController.text,
            'home_delivery': _homeDelivery,
            'delivery_fee': _readDeliveryFee(),
            'expected_total':
                double.parse(_calculateTotal().toStringAsFixed(2)),
            'items': [
              for (final item in _lineItems)
                {..._lineRequest(item), 'unit_price': item['unitPrice']},
            ],
          },
        };
    setState(() {
      _isProcessing = true;
      _pendingManualRequest = params;
    });
    Map<String, dynamic>? created;
    try {
      final response = await Supabase.instance.client
          .rpc('issue_manual_invoice', params: params);
      final document = Map<String, dynamic>.from(response as Map);
      final invoice = document['invoice'] as Map;
      final number = invoice['invoice_number'] as String;
      if (number.isEmpty ||
          invoice['id'] != _manualRequestId ||
          document['lines'] is! List) {
        throw const FormatException('Facture non confirmée');
      }
      if (!mounted) return;
      created = document;
      setState(() {
        _invoiceNumber = number;
        _issuedManual = document;
        _pendingManualRequest = null;
      });
    } on PostgrestException catch (error) {
      if (!mounted) return;
      if (const {'22023', '22003', '42501'}.contains(error.code)) {
        setState(() => _pendingManualRequest = null);
      }
      if (error.message == 'Invoice total changed' ||
          error.message == 'Invoice price changed') {
        await _reprice(customerId, _currency);
        if (mounted) {
          _showErrorSnackBar('Vérifiez le total actualisé avant de réessayer.');
        }
      } else {
        _showErrorSnackBar(
          error.code == '42501'
              ? 'Création de facture refusée pour ce compte ou ce client.'
              : _pendingManualRequest != null
                  ? 'Création non confirmée. Réessayez avec le même formulaire.'
                  : 'Vérifiez les dates, les montants et les conditionnements.',
        );
      }
    } catch (_) {
      if (mounted) {
        _showErrorSnackBar(
            'Création non confirmée. Réessayez avec le même formulaire.');
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
    if (mounted && created != null) await _offerManualPdf(created);
  }

  Future<void> _offerManualPdf(Map<String, dynamic> document) async {
    final invoice = Map<String, dynamic>.from(document['invoice'] as Map);
    final number = invoice['invoice_number'] as String;
    final option = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text('Facture $number créée')),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('Voir le PDF'),
              onTap: () => Navigator.pop(sheet, 'preview'),
            ),
            ListTile(
              leading: const Icon(Icons.ios_share_outlined),
              title: const Text('Partager le PDF'),
              onTap: () => Navigator.pop(sheet, 'share'),
            ),
            ListTile(
              leading: const Icon(Icons.print_outlined),
              title: const Text('Imprimer'),
              onTap: () => Navigator.pop(sheet, 'print'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || option == null) return;
    setState(() => _isProcessing = true);
    try {
      final bytes =
          await _buildInvoicePdf(issuedInvoice: invoice, manual: document);
      if (!mounted) return;
      if (option == 'print') {
        await Printing.layoutPdf(name: '$number.pdf', onLayout: (_) => bytes);
      } else if (option == 'preview') {
        await _previewInvoicePdf('$number.pdf', bytes);
      } else {
        await Printing.sharePdf(bytes: bytes, filename: '$number.pdf');
      }
    } catch (error) {
      debugPrint(
          'Échec de la génération ou de l’ouverture du PDF : ${error.runtimeType}');
      if (mounted) {
        _showErrorSnackBar('Facture créée. Le PDF n’a pas pu être ouvert.');
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _previewInvoicePdf(String filename, Uint8List bytes) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (previewContext) => Scaffold(
            appBar: AppBar(
              title: const Text('Aperçu de la facture'),
              actions: [
                IconButton(
                  tooltip: 'Télécharger le PDF',
                  icon: const Icon(Icons.download_outlined),
                  onPressed: () async {
                    try {
                      await FilePicker.platform
                          .saveFile(fileName: filename, bytes: bytes);
                    } catch (_) {
                      if (!previewContext.mounted) return;
                      ScaffoldMessenger.of(previewContext).showSnackBar(
                        const SnackBar(
                            content:
                                Text('Téléchargement impossible. Réessayez.')),
                      );
                    }
                  },
                ),
              ],
            ),
            body: PdfPreview(
              build: (_) => bytes,
              pdfFileName: filename,
              canChangeOrientation: false,
              canChangePageFormat: false,
              canDebug: false,
            ),
          ),
        ),
      );

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  String _formatCurrency(double amount) {
    return amount.toStringAsFixed(2).replaceAll('.', ',').replaceAllMapped(
          RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
          (Match m) => '${m[1]} ',
        );
  }

  void _showSuccessSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppTheme.successLight,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppTheme.errorLight,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _openConverter() {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
              16, 0, 16, 12 + MediaQuery.viewInsetsOf(sheet).bottom),
          child: const QuickCurrencyConverterWidget(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: CustomAppBar(
        title: 'Nouvelle facture',
        showBackButton: true,
        variant: CustomAppBarVariant.standard,
        actions: [
          IconButton(
            tooltip: 'Factures restaurant',
            onPressed: () => showRestaurantInvoices(context),
            icon: const Icon(Icons.receipt_long_outlined),
          ),
          IconButton(
            tooltip: 'Convertisseur rapide',
            icon: const Icon(Icons.calculate_outlined),
            onPressed: _isProcessing ? null : _openConverter,
          ),
        ],
      ),
      bottomNavigationBar: InvoiceSummaryWidget(
        total: _calculateTotal(),
        currency: _currency,
        onSaveDraft: _issuedManual == null && _pendingManualRequest == null
            ? _saveDraft
            : null,
        onCreateInvoice:
            _issuedManual != null || _canIssueManual ? _createInvoice : null,
        issued: _issuedManual != null,
        isProcessing: _isProcessing,
      ),
      body: AbsorbPointer(
        absorbing: _isProcessing ||
            _issuedManual != null ||
            _pendingManualRequest != null,
        child: FadeTransition(
          opacity: _formOpacity,
          child: SingleChildScrollView(
            padding: EdgeInsets.all(4.w),
            child: Column(
              children: [
                if (_canIssueInvoice || _canCreditDeliveryFee) ...[
                  InvoiceActionsMenu(
                    enabled: !_isProcessing,
                    onIssueFromOrder: _canIssueInvoice
                        ? () => _runInvoiceAction(_issueFromOrder)
                        : null,
                    onRecordPayment: _canIssueInvoice &&
                            (!_siteCashier || _cashPaymentAllowed)
                        ? () => _runInvoiceAction(_recordInvoicePayment)
                        : null,
                    onCreditReturnedItem: _canCreditDeliveryFee
                        ? () => _runInvoiceAction(_creditReturnedItem)
                        : null,
                    onCreditDeliveryFee: _canCreditDeliveryFee
                        ? () => _runInvoiceAction(_creditDeliveryFee)
                        : null,
                  ),
                  if (_siteCashier && !_cashPaymentAllowed)
                    const Text(
                        'Encaissement disponible après ouverture de caisse approuvée.'),
                  const SizedBox(height: AppTheme.spaceLarge),
                ],
                InvoiceHeaderWidget(
                  invoiceNumber: _invoiceNumber,
                  selectedCustomer: _selectedCustomerData?['name'] as String?,
                  onCustomerTap: _selectCustomer,
                  onNewCustomer: _newCustomer,
                ),
                SizedBox(height: 2.h),
                LineItemsWidget(
                  lineItems: _lineItems,
                  currency: _currency,
                  onAddProduct: _addProduct,
                  onEditItem: _editLineItem,
                  onRemoveItem: _removeLineItem,
                ),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    'Sous-total : ${_formatCurrency(_calculateSubtotal())} $_currency'
                    ' · TVA : ${_formatCurrency(_calculateTax())} $_currency',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: AppTheme.spaceLarge),
                if (_paymentSettings case final settings?) ...[
                  DropdownButtonFormField<String>(
                    key: ValueKey(settings),
                    initialValue: _paymentMode,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'Mode de paiement'),
                    items: [
                      for (final mode in settings.modes)
                        DropdownMenuItem(
                          value: mode,
                          child: Text(InvoicePaymentSettings.labels[mode]!),
                        ),
                    ],
                    onChanged: (mode) {
                      if (mode != null) _setPaymentMode(mode);
                    },
                  ),
                  if (_paymentMode == 'term')
                    DropdownButtonFormField<int>(
                      initialValue: _paymentDays,
                      decoration:
                          const InputDecoration(labelText: 'Délai de paiement'),
                      items: [
                        for (final day in settings.days)
                          DropdownMenuItem(
                              value: day, child: Text('$day jours')),
                      ],
                      onChanged: (day) {
                        if (day != null) setState(() => _paymentDays = day);
                      },
                    ),
                  if (_paymentMode == 'delivery')
                    TextButton.icon(
                      onPressed: () => _selectDate(false),
                      icon: const Icon(Icons.event_outlined),
                      label: Text(_deliveryDate == null
                          ? 'Choisir la date de livraison'
                          : 'Livraison prévue le ${_formatDate(_deliveryDate!)}'),
                    ),
                  if (_termsController.text.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(_termsController.text),
                    ),
                ] else if (_paymentSettingsFailed)
                  TextButton(
                    onPressed: _loadInvoicePaymentSettings,
                    child: const Text('Recharger les conditions de paiement'),
                  )
                else
                  const LinearProgressIndicator(),
                InvoiceDetailsWidget(
                  issueDate: _issueDate,
                  dueDate: _dueDate,
                  currency: _currency,
                  paymentMethod: _paymentMethod,
                  onIssueDateTap: () => _selectDate(true),
                  onDueDateTap: _paymentMode == 'delivery'
                      ? () => _selectDate(false)
                      : null,
                  onCurrencyTap: _selectCurrency,
                  onPaymentMethodTap: _selectPaymentMethod,
                ),
                SizedBox(height: 2.h),
                SizedBox(height: 2.h),
                NotesWidget(notesController: _notesController),
                SwitchListTile(
                  title: const Text('Livraison à domicile'),
                  value: _homeDelivery,
                  onChanged: _isProcessing
                      ? null
                      : (value) => setState(() => _homeDelivery = value),
                ),
                if (_homeDelivery)
                  TextField(
                    controller: _deliveryFeeController,
                    enabled: !_isProcessing,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Frais de livraison facultatifs',
                      suffixText: _currency,
                      errorText: _readDeliveryFee() == null
                          ? 'Montant invalide'
                          : null,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
