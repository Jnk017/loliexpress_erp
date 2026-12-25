import '../../widgets/cash_count_grid.dart';
import '../stock_sessions/stock_sessions.dart';
import '../../widgets/master_change_workflow.dart';
import '../../widgets/session_account_action.dart';
import 'package:file_picker/file_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';

import '../../widgets/screen_state_view.dart';
import '../../widgets/create_reference_form.dart';
import '../../widgets/treasury_account_picker.dart';
import '../supplier_rebates/supplier_rebates_screen.dart';
import 'package:sizer/sizer.dart';
import 'package:intl/intl.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../theme/app_theme.dart';
import '../../services/company_settings_service.dart';
import '../../services/document_service.dart';
import '../../services/purchase_service.dart';
import '../../services/role_service.dart';
import '../../widgets/custom_app_bar.dart';
import '../../widgets/custom_bottom_bar.dart';
import '../../widgets/role_workspace_panel.dart';

class PurchasesScreen extends StatefulWidget {
  const PurchasesScreen({super.key, this.receiptsOnly = false});

  final bool receiptsOnly;

  @override
  State<PurchasesScreen> createState() => _PurchasesScreenState();
}

class _PurchasesScreenState extends State<PurchasesScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  bool _isLoading = false;
  List<Map<String, dynamic>> _purchases = [];
  String? _errorMessage;
  bool get _canCreatePurchase =>
      RoleService.instance.hasPermission('purchases.manage');

  bool get _showReceiptsOnly =>
      widget.receiptsOnly ||
      (RoleService.instance.hasPermission('purchases.receive') &&
          !RoleService.instance.hasPermission('purchases.manage') &&
          !RoleService.instance.hasPermission('purchases.settle'));

  final List<String> _statusTabs = ['Tous', 'En attente', 'Reçus'];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _statusTabs.length, vsync: this);
    _tabController.addListener(_onTabChanged);
    _loadPurchases();
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (!_tabController.indexIsChanging) {
      _loadPurchases();
    }
  }

  String? _getStatusFilter() {
    switch (_tabController.index) {
      case 1:
        return 'pending';
      case 2:
        return 'received';
      default:
        return null;
    }
  }

  Future<void> _loadPurchases() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final service = PurchaseService.instance;
      final purchases = _showReceiptsOnly
          ? await service.getWarehouseReceiptQueue()
          : await service.getPurchases(status: _getStatusFilter());
      if (!mounted) return;
      setState(() {
        _purchases = purchases;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Impossible de charger les achats.';
        _isLoading = false;
      });
    }
  }

  Color _getStatusColor(String? status) {
    switch (status) {
      case 'received':
        return Colors.green;
      case 'pending':
        return Colors.orange;
      case 'cancelled':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  String _getStatusLabel(String? status) {
    switch (status) {
      case 'received':
        return 'Reçu';
      case 'pending':
        return 'En attente';
      case 'cancelled':
        return 'Annulé';
      default:
        return 'Inconnu';
    }
  }

  Color _getPaymentStatusColor(String? paymentStatus) {
    switch (paymentStatus) {
      case 'paid':
        return Colors.green;
      case 'partial':
        return Colors.orange;
      case 'pending':
        return Colors.red.shade300;
      default:
        return Colors.grey;
    }
  }

  String _getPaymentStatusLabel(String? paymentStatus) {
    switch (paymentStatus) {
      case 'paid':
        return 'Payé';
      case 'partial':
        return 'Partiel';
      case 'pending':
        return 'Non payé';
      default:
        return 'Inconnu';
    }
  }

  Future<void> _showCreatePurchaseDialog() async {
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const _CreatePurchaseDialog(),
    );
    if (mounted) await _loadPurchases();
  }

  Future<void> _openPurchaseOperations(Map<String, dynamic> purchase) async {
    final client = Supabase.instance.client;
    final userId = client.auth.currentUser?.id;
    if (userId == null) return;
    final service = PurchaseService.instance;
    try {
      final profile = await client
          .from('user_profiles')
          .select('role,is_active,must_change_password')
          .eq('id', userId)
          .maybeSingle();
      if (!mounted ||
          profile == null ||
          profile['is_active'] != true ||
          profile['must_change_password'] != false) {
        return;
      }
      final roles = RoleService.instance;
      final purchaseId = purchase['id'] as String;
      final detail = await service.getPurchaseById(purchaseId);
      if (!mounted || detail == null) return;
      final lines = List<Map<String, dynamic>>.from(
        detail['purchase_items'] as List,
      );
      final bills = List<Map<String, dynamic>>.from(
        detail['supplier_bills'] as List,
      );
      final currency = detail['currency'] as String;
      final canReceive = (roles.hasPermission('purchases.receive') ||
              roles.hasPermission('purchases.manage')) &&
          const ['pending', 'partial'].contains(detail['status']);
      final canBill = roles.hasPermission('purchases.bill') &&
          detail['status'] != 'cancelled';
      final canPay = roles.hasPermission('purchases.settle') &&
          detail['status'] != 'cancelled';
      final canReadProof = (roles.hasPermission('purchases.manage') ||
          roles.hasPermission('purchases.settle'));
      final canAttachProof = roles.hasPermission('purchases.manage');
      if (!canReceive && !canBill && !canPay && !canReadProof) return;
      final actions = [
        if (canReadProof)
          (
            'documents',
            Icons.description_outlined,
            'Consulter les justificatifs',
          ),
        if (canAttachProof)
          ('attach', Icons.attach_file, 'Joindre une facture d’achat'),
        if (canReceive)
          ('receive', Icons.inventory_2_outlined, 'Réceptionner des articles'),
        if (canBill)
          (
            'bill',
            Icons.receipt_long_outlined,
            'Enregistrer une facture fournisseur',
          ),
        if (canPay)
          ('pay', Icons.payments_outlined, 'Enregistrer un règlement'),
      ];
      final operation = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    'Achat ${detail['purchase_number']}',
                    style: Theme.of(sheetContext).textTheme.titleLarge,
                  ),
                ),
                for (var index = 0; index < actions.length; index++) ...[
                  if (index > 0) const Divider(height: 1),
                  ListTile(
                    leading: Icon(actions[index].$2),
                    title: Text(actions[index].$3),
                    onTap: () => Navigator.pop(sheetContext, actions[index].$1),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
      if (!mounted || operation == null) return;

      if (operation == 'documents') {
        await _showPurchaseDocuments(purchaseId);
      } else if (operation == 'attach') {
        final file = await _pickPurchaseProof();
        if (!mounted || file == null) return;
        await _uploadPurchaseProof(purchaseId, file);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Facture jointe à l’achat.')),
          );
        }
      } else if (operation == 'receive') {
        final line = await _choosePurchaseRow(
          'Article à réceptionner',
          lines.where(
            (row) =>
                (row['quantity'] as int) >
                (row['received_quantity'] as int? ?? 0),
          ),
          (row) =>
              "${row['products']?['name'] ?? 'Article'} · ${_receiptQuantityLabel(row, (row['quantity'] as int) - (row['received_quantity'] as int? ?? 0))}",
        );
        if (!mounted || line == null) return;
        final warehouses = await service.getReceiptWarehouses(
          line['id'] as String,
        );
        if (!mounted) return;
        final warehouse = await _choosePurchaseRow(
          'Entrepôt de réception',
          warehouses,
          (row) => row['name'] as String,
          emptyMessage: 'Aucun entrepôt actif ne peut recevoir cet achat.',
        );
        if (!mounted || warehouse == null) return;
        if (!await _canReceiveAt(warehouse['id'] as String) || !mounted) return;
        final requestId = newRequestId();
        await _submitPurchaseOperation(
          'Réception physique',
          [_receiptInputLabel(line)],
          (values) async {
            final quantity = int.tryParse(values.single);
            if (quantity == null || quantity <= 0) {
              throw const FormatException('Quantité invalide');
            }
            await service.receivePurchaseItem(
              purchaseItemId: line['id'] as String,
              warehouseId: warehouse['id'] as String,
              quantity: quantity,
              requestId: requestId,
            );
          },
        );
      } else if (operation == 'bill') {
        await _submitPurchaseOperation(
          'Facture fournisseur',
          [
            'Numéro de facture',
            'Date de facture (AAAA-MM-JJ)',
            'Échéance (AAAA-MM-JJ)',
            'Marchandises HT hors livraison ($currency)',
            'Livraison HT ($currency, 0 si aucune)',
            'Total TTC ($currency)',
          ],
          (values) async {
            for (final index in [1, 2]) {
              final date = DateTime.tryParse(values[index]);
              if (date == null ||
                  DateFormat('yyyy-MM-dd').format(date) != values[index]) {
                throw const FormatException(
                  'Saisissez les dates au format AAAA-MM-JJ.',
                );
              }
            }
            final goods = double.tryParse(values[3].replaceAll(',', '.'));
            final delivery = double.tryParse(values[4].replaceAll(',', '.'));
            if (goods == null ||
                delivery == null ||
                !goods.isFinite ||
                !delivery.isFinite ||
                goods < 0 ||
                delivery < 0) {
              throw const FormatException(
                'Indiquez les montants HT, ou 0 si aucun.',
              );
            }
            await service.registerSupplierBill(
              purchaseId: purchaseId,
              billNumber: values[0],
              invoiceDate: values[1],
              dueDate: values[2],
              merchandiseNet: goods,
              deliveryNet: delivery,
              amount: _readOperationAmount(values[5]),
            );
          },
        );
      } else {
        final bill = await _choosePurchaseRow(
          'Facture à régler',
          bills.where(
            (row) => (row['amount'] as num) > (row['amount_paid'] as num),
          ),
          (row) =>
              "${row['bill_number']} · ${(row['amount'] as num) - (row['amount_paid'] as num)} ${row['currency']}",
        );
        if (!mounted || bill == null) return;
        final requestId = newRequestId();
        final account = await pickTreasuryAccount(
          context,
          bill['currency'] as String,
          incoming: false,
          includeMobileMoney: true,
          document: (kind: 'supplier_bill', id: bill['id'] as String),
        );
        if (!mounted || account == null) return;
        await _submitPurchaseOperation(
          'Règlement fournisseur',
          ['Montant (${bill['currency']})', 'Référence du règlement'],
          (values) async {
            final amount = _readOperationAmount(values[0]);
            final due = (bill['amount'] as num) - (bill['amount_paid'] as num);
            if (amount > due) {
              throw FormatException(
                'Le montant dépasse le reste dû de $due ${bill['currency']}.',
              );
            }
            final cashNotes = account.kind == 'cash' && mounted
                ? await confirmCashDenominations(context,
                    currency: bill['currency'] as String,
                    amount: amount,
                    title: 'Billetage du règlement fournisseur')
                : null;
            if (account.kind == 'cash' && cashNotes == null) {
              throw const FormatException(
                  'Confirmez le billetage pour régler en espèces.');
            }
            await service.recordSupplierBillPayment(
              billId: bill['id'] as String,
              amount: amount,
              currency: bill['currency'] as String,
              reference: values[1],
              requestId: requestId,
              accountKind: account.kind,
              paymentMethod: account.method,
              accountId: account.id,
              cashNotes: cashNotes,
            );
          },
          supplierSettlement: true,
        );
      }
      if (mounted) await _loadPurchases();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Opération fournisseur indisponible.')),
      );
    }
  }

  Future<void> _showPurchaseDocuments(String purchaseId) async {
    final service = DocumentService();
    final files = await service.getPurchaseDocuments(purchaseId);
    if (!mounted) return;
    final file = await _choosePurchaseRow(
      'Justificatifs de l’achat',
      files,
      (row) => row['file_name'] as String,
    );
    if (file == null || !mounted) return;
    final url = await service.getDocumentUrl(file['file_path'] as String);
    if (!mounted) return;
    if (!await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    )) {
      throw StateError('Application indisponible');
    }
  }

  String _supplierSettlementError(PostgrestException error) => switch ((
        error.code,
        error.message,
      )) {
        ('55000', final message) => message,
        ('42501', 'Treasury account and operation warehouse differ') =>
          'Choisissez une caisse ou un compte autorisé pour le site de cet achat.',
        ('42501', _) => 'Ce règlement fournisseur est hors de votre périmètre.',
        ('22023', 'Bank account unavailable or insufficient balance') ||
        (
          '22023',
          'Cash register unavailable or insufficient balance',
        ) =>
          'Compte de règlement indisponible ou solde disponible insuffisant.',
        ('22023', 'Payment exceeds supplier debt or currency differs') =>
          'Le montant dépasse le reste dû ou la devise diffère de celle de la facture.',
        ('22023', 'Payment request already used with different details') =>
          'Une tentative existe avec des données différentes. Fermez puis rouvrez le règlement.',
        ('22023', 'Supplier bill unavailable') ||
        ('P0002', _) =>
          'La facture fournisseur est introuvable ou ne peut plus être réglée.',
        ('22023', _) =>
          'Vérifiez le compte, la devise et les données du règlement.',
        _ =>
          'Règlement non confirmé. Actualisez la facture avant de réessayer.',
      };

  double _readOperationAmount(String value) {
    final text = value.replaceAll(',', '.');
    if (!RegExp(r'^\d{1,10}(\.\d{1,2})?$').hasMatch(text)) {
      throw const FormatException('Montant invalide');
    }
    final amount = double.parse(text);
    if (amount <= 0) throw const FormatException('Montant invalide');
    return amount;
  }

  Future<Map<String, dynamic>?> _choosePurchaseRow(
    String title,
    Iterable<Map<String, dynamic>> rows,
    String Function(Map<String, dynamic>) label, {
    String emptyMessage = 'Aucun élément disponible.',
  }) {
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          if (rows.isEmpty)
            ScreenStateView(
              icon: Icons.inventory_2_outlined,
              message: emptyMessage,
              actionLabel: 'Fermer',
              onAction: () => Navigator.pop(context),
            ),
          for (final row in rows)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, row),
              child: Text(label(row)),
            ),
        ],
      ),
    );
  }

  Future<void> _submitPurchaseOperation(
    String title,
    List<String> fields,
    Future<void> Function(List<String>) submit, {
    bool supplierSettlement = false,
  }) async {
    final values = List<String>.filled(fields.length, '');
    var busy = false;
    var submitted = false;
    String? error;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (dialogContext, update) => PopScope(
          canPop: !busy,
          child: AlertDialog(
            title: Text(title),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var index = 0; index < fields.length; index++)
                    TextField(
                      enabled: !submitted,
                      decoration: InputDecoration(labelText: fields[index]),
                      onChanged: (value) => values[index] = value.trim(),
                    ),
                  if (error != null) Text(error!),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(dialogContext),
                child: const Text('Fermer'),
              ),
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        if (values.any((value) => value.isEmpty)) {
                          update(() => error = 'Tous les champs sont requis.');
                          return;
                        }
                        update(() {
                          busy = true;
                          error = null;
                        });
                        try {
                          await submit(values);
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext);
                          }
                        } on FormatException catch (e) {
                          if (dialogContext.mounted) {
                            update(() {
                              busy = false;
                              error = e.message;
                            });
                          }
                        } on PostgrestException catch (e) {
                          if (dialogContext.mounted) {
                            update(() {
                              busy = false;
                              error = supplierSettlement
                                  ? _supplierSettlementError(e)
                                  : switch (e.code) {
                                      'P4301' =>
                                        'L’entrepôt ne correspond pas à la destination de l’achat.',
                                      '42501' =>
                                        'Vous n’avez pas accès à cet achat ou à son dépôt de réception.',
                                      '22023' =>
                                        'Vérifiez le statut de l’achat, l’unité et la quantité restante.',
                                      'P0002' =>
                                        'Cette ligne d’achat est introuvable.',
                                      'P4202' =>
                                        'Rapprochez le solde et le journal de cet entrepôt avant la réception.',
                                      'P4204' =>
                                        'La quantité convertie dépasse la capacité du stock.',
                                      _ =>
                                        'Opération non confirmée. Vérifiez les données.',
                                    };
                            });
                          }
                        } catch (_) {
                          if (dialogContext.mounted) {
                            update(() {
                              busy = false;
                              submitted = true;
                              error =
                                  'Opération non confirmée. Réessayez ou vérifiez les données.';
                            });
                          }
                        }
                      },
                child: Text(submitted ? 'Réessayer' : 'Enregistrer'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _receiptInputLabel(Map<String, dynamic> line) {
    final unit = line['purchase_unit'] as String?;
    return unit == null ? 'Quantité reçue' : 'Quantité reçue ($unit)';
  }

  String _receiptQuantityLabel(Map<String, dynamic> line, int remaining) {
    final unit = line['purchase_unit'] as String?;
    final stockUnit = line['stock_unit'] as String?;
    final factor = line['base_units_per_purchase_unit'] as int? ?? 1;
    if (unit == null) return '$remaining restant(s)';
    if (factor == 1 && unit == stockUnit) return '$remaining $unit restant(s)';
    return '$remaining $unit restant(s) · ${remaining * factor} $stockUnit';
  }

  Future<bool> _canReceiveAt(String site) async {
    if (await StockSessions.isOpen(site)) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Une ouverture de stock approuvée est nécessaire pour réceptionner.',
          ),
        ),
      );
    }
    return false;
  }

  Future<void> _receiveWarehouseLine(Map<String, dynamic> line) async {
    try {
      final warehouses = await PurchaseService.instance.getReceiptWarehouses(
        line['purchase_item_id'] as String,
      );
      if (!mounted) return;
      final warehouse = await _choosePurchaseRow(
        'Entrepôt de réception',
        warehouses,
        (row) => row['name'] as String,
        emptyMessage: 'Aucun entrepôt actif ne peut recevoir cet article.',
      );
      if (!mounted || warehouse == null) return;
      if (!await _canReceiveAt(warehouse['id'] as String) || !mounted) return;
      final requestId = newRequestId();
      await _submitPurchaseOperation(
        'Réception physique',
        [_receiptInputLabel(line)],
        (values) async {
          final quantity = int.tryParse(values.single);
          final remaining = line['remaining_quantity'] as int;
          if (quantity == null || quantity < 1 || quantity > remaining) {
            throw FormatException('Saisissez une quantité de 1 à $remaining.');
          }
          await PurchaseService.instance.receivePurchaseItem(
            purchaseItemId: line['purchase_item_id'] as String,
            warehouseId: warehouse['id'] as String,
            quantity: quantity,
            requestId: requestId,
          );
        },
      );
      if (mounted) await _loadPurchases();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Impossible de préparer la réception.')),
      );
    }
  }

  Widget _buildWarehouseReceiptQueue() {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Réception des marchandises'),
        actions: [
          const SessionAccountAction(),
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _isLoading ? null : _loadPurchases,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _errorMessage != null
                ? ScreenStateView.error(
                    message: _errorMessage!,
                    onAction: _loadPurchases,
                  )
                : _purchases.isEmpty
                    ? ScreenStateView(
                        icon: Icons.inventory_2_outlined,
                        title: 'Aucun article à réceptionner',
                        message:
                            'Les achats en attente de réception apparaîtront ici.',
                        actionLabel: 'Actualiser',
                        onAction: _loadPurchases,
                      )
                    : ListView(
                        children: [
                          for (final line in _purchases)
                            ListTile(
                              title: Text(line['product_name'] as String),
                              subtitle: Text(
                                '${line['purchase_number']} · '
                                '${_receiptQuantityLabel(line, line['remaining_quantity'] as int)}',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => _receiveWarehouseLine(line),
                            ),
                        ],
                      ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_showReceiptsOnly) return _buildWarehouseReceiptQueue();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: CustomAppBar(
        title: 'Achats',
        root: !Navigator.of(context).canPop(),
        showBackButton: Navigator.of(context).canPop(),
        actions: [
          if (const [
            UserRole.admin,
            UserRole.comptable,
          ].contains(RoleService.instance.currentRole))
            IconButton(
              tooltip: 'Ristournes fournisseurs',
              icon: const Icon(Icons.payments_outlined),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => const SupplierRebatesScreen(),
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadPurchases,
            tooltip: 'Actualiser',
          ),
        ],
      ),
      body: Column(
        children: [
          if (RoleService.instance.currentRole == UserRole.acheteur)
            RoleWorkspacePanel(onNewPurchase: _showCreatePurchaseDialog),
          Container(
            color: theme.cardColor,
            child: TabBar(
              controller: _tabController,
              labelColor: theme.primaryColor,
              unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
              indicatorColor: theme.primaryColor,
              tabs: _statusTabs.map((t) => Tab(text: t)).toList(),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadPurchases,
              child: _buildBody(),
            ),
          ),
        ],
      ),
      floatingActionButton: _canCreatePurchase
          ? FloatingActionButton(
              onPressed: _showCreatePurchaseDialog,
              tooltip: 'Nouvel achat',
              child: const Icon(Icons.add),
            )
          : null,
      bottomNavigationBar: const CustomBottomBar(currentIndex: 0),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null) {
      return ScreenStateView.error(
        message: 'Impossible de charger les achats.',
        onAction: _loadPurchases,
      );
    }

    if (_purchases.isEmpty) {
      return ScreenStateView(
        icon: Icons.shopping_bag_outlined,
        message: 'Aucun achat trouvé.',
        actionLabel: 'Nouvel achat',
        onAction: _canCreatePurchase ? _showCreatePurchaseDialog : null,
      );
    }

    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        3.w,
        3.w,
        3.w,
        (_canCreatePurchase ? 88 : 24) + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: _purchases.length,
      itemBuilder: (context, index) => _buildPurchaseCard(_purchases[index]),
    );
  }

  Widget _buildPurchaseCard(Map<String, dynamic> purchase) {
    final theme = Theme.of(context);
    final supplier = purchase['suppliers'] as Map<String, dynamic>?;
    final supplierName = supplier?['company_name'] ?? 'Fournisseur inconnu';
    final status = purchase['status'] as String?;
    final paymentStatus = purchase['payment_status'] as String?;
    final currency = purchase['currency'] ?? 'CDF';
    final totalAmount = (purchase['total_amount'] as num?)?.toDouble() ?? 0;
    final createdAt = purchase['created_at'] as String?;

    String formattedDate = '';
    if (createdAt != null) {
      try {
        final date = DateTime.parse(createdAt);
        formattedDate = DateFormat('dd/MM/yyyy').format(date);
      } catch (_) {
        formattedDate = createdAt;
      }
    }

    final formattedAmount = NumberFormat.currency(
      symbol: '$currency ',
      decimalDigits: currency == 'USD' ? 2 : 0,
    ).format(totalAmount);

    return Card(
      margin: EdgeInsets.only(bottom: 1.5.h),
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: EdgeInsets.all(3.w),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    supplierName,
                    style: TextStyle(
                      fontSize: 13.sp,
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 2.w,
                    vertical: 0.5.h,
                  ),
                  decoration: BoxDecoration(
                    color: _getStatusColor(status).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _getStatusLabel(status),
                    style: TextStyle(
                      fontSize: 10.sp,
                      fontWeight: FontWeight.w600,
                      color: _getStatusColor(status),
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: 1.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(Icons.calendar_today, size: 14, color: Colors.grey),
                    SizedBox(width: 1.w),
                    Text(
                      formattedDate,
                      style: TextStyle(fontSize: 11.sp, color: Colors.grey),
                    ),
                  ],
                ),
                Text(
                  formattedAmount,
                  style: TextStyle(
                    fontSize: 13.sp,
                    fontWeight: FontWeight.bold,
                    color: theme.primaryColor,
                  ),
                ),
              ],
            ),
            TextButton(
              onPressed: () => _openPurchaseOperations(purchase),
              child: const Text('Réception, facture et règlement'),
            ),
            SizedBox(height: 1.h),
            Row(
              children: [
                Icon(Icons.payment, size: 14, color: Colors.grey),
                SizedBox(width: 1.w),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 1.5.w,
                    vertical: 0.3.h,
                  ),
                  decoration: BoxDecoration(
                    color: _getPaymentStatusColor(
                      paymentStatus,
                    ).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _getPaymentStatusLabel(paymentStatus),
                    style: TextStyle(
                      fontSize: 9.sp,
                      fontWeight: FontWeight.w500,
                      color: _getPaymentStatusColor(paymentStatus),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<PlatformFile?> _pickPurchaseProof() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
    withData: true,
  );
  final file = result?.files.single;
  if (file == null) return null;
  final bytes = file.bytes;
  if (bytes == null ||
      bytes.isEmpty ||
      bytes.length > 5 * 1024 * 1024 ||
      !const [
        'pdf',
        'jpg',
        'jpeg',
        'png',
        'webp',
      ].contains(file.extension?.toLowerCase())) {
    throw const FormatException('Justificatif invalide');
  }
  return file;
}

Future<void> _uploadPurchaseProof(String id, PlatformFile file) async {
  await DocumentService().uploadDocumentBytes(
    entityType: 'purchase_order',
    entityId: id,
    fileName: file.name,
    bytes: file.bytes!,
    description: 'Facture d’achat',
  );
}

class _CreatePurchaseDialog extends StatefulWidget {
  const _CreatePurchaseDialog();

  @override
  State<_CreatePurchaseDialog> createState() => _CreatePurchaseDialogState();
}

class _CreatePurchaseDialogState extends State<_CreatePurchaseDialog> {
  bool _isLoading = false;
  bool _isSubmitting = false;
  List<Map<String, dynamic>> _suppliers = [];
  List<Map<String, dynamic>> _catalogue = [];
  List<Map<String, dynamic>> get _products => _catalogue
      .where((product) => product['supplier_id'] == _selectedSupplierId)
      .toList();
  bool get _canChangeSupplier =>
      _editing &&
      _items.every(
        (item) =>
            item.productId == null && item.quantity == 0 && item.unitCost == 0,
      );
  String? _selectedSupplierId;
  String _selectedCurrency = 'CDF';
  String _stockPurpose = 'resale';
  String? _selectedSiteId;
  List<Map<String, dynamic>> _sites = [];

  List<String> get _destinations => List<String>.from(
        _sites
                .where((row) => row['id'] == _selectedSiteId)
                .firstOrNull?['destinations'] as List? ??
            const [],
      );

  void _selectSite(String? site) {
    _selectedSiteId = site;
    if (!_destinations.contains(_stockPurpose)) {
      _stockPurpose = _destinations.firstOrNull ?? 'resale';
    }
  }

  bool _currencySelected = false;
  final List<_PurchaseItem> _items = [_PurchaseItem()];
  PlatformFile? _proof;
  String? _savedPurchaseId;
  String? _formError;
  bool _lookupFailed = false;

  bool get _editing => !_isSubmitting && _savedPurchaseId == null;

  @override
  void initState() {
    super.initState();
    _loadData();
    _loadDefaultCurrency();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _lookupFailed = false;
    });
    try {
      final results = await Future.wait([
        PurchaseService.instance.getSuppliers(),
        PurchaseService.instance.getProcurementProductChoices(),
        PurchaseService.instance.getPurchaseSites(),
      ]);
      if (!mounted) return;
      setState(() {
        _suppliers =
            results[0].where((row) => row['is_active'] == true).toList();
        _catalogue = results[1];
        _sites = results[2];
        if (!_editing) return;
        if (!_sites.any((row) => row['id'] == _selectedSiteId)) {
          _selectSite(
            _sites.length == 1 ? _sites.single['id'] as String : null,
          );
        }
        if (!_suppliers.any((row) => row['id'] == _selectedSupplierId)) {
          _selectedSupplierId = null;
        }
        final available = {for (final product in _products) product['id']};
        final previousCount = _items.length;
        _items.removeWhere(
          (item) =>
              item.productId != null && !available.contains(item.productId),
        );
        if (_items.length != previousCount) {
          _formError =
              'Certaines références ne sont plus disponibles chez ce fournisseur.';
        }
        if (_items.isEmpty) _items.add(_PurchaseItem());
      });
    } catch (_) {
      if (mounted) setState(() => _lookupFailed = true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadDefaultCurrency() async {
    try {
      final currency = await const CompanySettingsService().loadOrderCurrency();
      if (mounted && _editing && !_currencySelected && currency == 'USD') {
        setState(() => _selectedCurrency = 'USD');
      }
    } catch (_) {
      // Reference lists are independent of the company currency preference.
    }
  }

  Future<void> _selectProof() async {
    try {
      final file = await _pickPurchaseProof();
      if (mounted && file != null) setState(() => _proof = file);
    } catch (_) {
      if (mounted) {
        setState(
          () => _formError = 'Choisissez un PDF ou une image de 5 Mo maximum.',
        );
      }
    }
  }

  Future<void> _createSupplier() async {
    Map<String, dynamic>? supplier;
    final created = await showCreateReferenceForm(
      context,
      title: 'Nouveau fournisseur',
      save: (name, address) async {
        supplier = await PurchaseService.instance.createSupplier({
          'company_name': name,
          'address': address,
          'is_active': true,
        });
      },
    );
    if (!created || !mounted || supplier == null) return;
    setState(() {
      _suppliers = [..._suppliers, supplier!];
      _selectedSupplierId = supplier!['id'] as String;
    });
  }

  Future<void> _editSupplier() async {
    final supplier =
        _suppliers.where((row) => row['id'] == _selectedSupplierId).firstOrNull;
    if (supplier == null) return;
    Map<String, dynamic>? saved;
    final submitted = await showMasterRecordEditor(
      context,
      entity: 'supplier',
      title: 'Modifier le fournisseur',
      row: supplier,
      fields: const {
        'company_name': 'Nom',
        'contact_person': 'Contact',
        'address': 'Adresse',
        'phone': 'Téléphone',
        'email': 'E-mail',
      },
      updateRecord: (patch) async {
        saved = await PurchaseService.instance.updateSupplier(
          supplier['id'] as String,
          patch,
        );
      },
    );
    if (!submitted || !mounted) return;
    if (saved case final row?) {
      setState(() {
        _suppliers = _suppliers
            .map((item) => item['id'] == row['id'] ? row : item)
            .toList();
      });
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          MasterChanges.reviewer
              ? 'Fournisseur modifié.'
              : 'Demande envoyée pour validation.',
        ),
      ),
    );
  }

  void _addItem() {
    setState(() {
      _items.add(_PurchaseItem());
    });
  }

  void _removeItem(int index) {
    setState(() {
      _items.removeAt(index);
    });
  }

  double get _totalAmount {
    double total = 0;
    for (final item in _items) {
      total += item.quantity * item.unitCost;
    }
    return total;
  }

  Future<void> _submit() async {
    if (_isSubmitting || (_savedPurchaseId == null && _lookupFailed)) return;
    final proof = _proof;
    if (_savedPurchaseId == null) {
      if (_selectedSupplierId == null) {
        setState(() => _formError = 'Sélectionnez un fournisseur.');
        return;
      }
      if (_selectedSiteId == null || !_destinations.contains(_stockPurpose)) {
        setState(
          () => _formError =
              'Sélectionnez un site et une destination de stock compatibles.',
        );
        return;
      }
      final available = {for (final product in _products) product['id']};
      if (_items.isEmpty ||
          _items.any(
            (item) =>
                !available.contains(item.productId) ||
                item.quantity <= 0 ||
                item.stockQuantity > 2147483647 ||
                !item.unitCost.isFinite ||
                item.unitCost <= 0,
          )) {
        setState(
          () => _formError =
              'Renseignez le produit, la quantité et le coût de chaque ligne.',
        );
        return;
      }
    }
    setState(() {
      _isSubmitting = true;
      _formError = null;
    });
    try {
      if (_savedPurchaseId == null) {
        final purchase = await PurchaseService.instance.createPurchase(
          supplierId: _selectedSupplierId!,
          items: [
            for (final item in _items)
              {
                'product_id': item.productId!,
                'quantity': item.quantity,
                'unit_cost': item.unitCost,
                'purchase_unit': item.purchaseUnit,
                'base_units_per_purchase_unit': item.packagingFactor,
              },
          ],
          currency: _selectedCurrency,
          stockPurpose: _stockPurpose,
          siteId: _selectedSiteId!,
        );
        _savedPurchaseId = purchase['id'] as String;
      }
      if (proof != null) await _uploadPurchaseProof(_savedPurchaseId!, proof);
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Achat enregistré.')));
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _formError = switch (error.code) {
          'P4201' =>
            'Une référence ne correspond plus au fournisseur. Rechargez le catalogue.',
          'P4202' =>
            'L’unité de stock de ce produit doit être rapprochée avant un nouvel achat.',
          'P4203' =>
            'Le conditionnement a changé. Sélectionnez à nouveau le produit.',
          'P4204' => 'La quantité convertie dépasse la capacité du stock.',
          _ => _savedPurchaseId == null
              ? 'L’achat n’a pas pu être enregistré.'
              : 'L’achat est enregistré. Réessayez de joindre la facture.',
        };
      });
      if (error.code == 'P4201' || error.code == 'P4203') await _loadData();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _formError = _savedPurchaseId == null
            ? 'L’achat n’a pas pu être enregistré.'
            : 'L’achat est enregistré. La facture n’a pas été jointe. Réessayez l’envoi.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_isSubmitting,
      child: Dialog(
        insetPadding: EdgeInsets.symmetric(horizontal: 4.w, vertical: 3.h),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: _isLoading
            ? SizedBox(
                height: 30.h,
                child: const Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.all(AppTheme.spaceSection),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Nouvel achat', style: theme.textTheme.titleLarge),
                    const SizedBox(height: AppTheme.spaceLarge),
                    if (_lookupFailed)
                      TextButton(
                        onPressed: _editing ? _loadData : null,
                        child: const Text(
                          'Réessayer le chargement des références',
                        ),
                      ),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      key: ValueKey(_selectedSupplierId),
                      initialValue: _selectedSupplierId,
                      decoration: const InputDecoration(
                        labelText: 'Fournisseur',
                        prefixIcon: Icon(Icons.business),
                      ),
                      items: _suppliers
                          .map(
                            (s) => DropdownMenuItem<String>(
                              value: s['id'] as String,
                              child: Text(s['company_name'] ?? 'Sans nom'),
                            ),
                          )
                          .toList(),
                      onChanged: !_canChangeSupplier || _suppliers.isEmpty
                          ? null
                          : (value) => setState(() {
                                _selectedSupplierId = value;
                                _formError = null;
                              }),
                    ),
                    if (_editing && !_canChangeSupplier)
                      const Text(
                        'Retirez les lignes saisies pour changer de fournisseur.',
                      ),
                    if (_suppliers.isEmpty && !_lookupFailed)
                      const Text(
                        'Aucun fournisseur actif. Créez un fournisseur pour continuer.',
                      ),
                    if (const [
                      UserRole.admin,
                      UserRole.acheteur,
                    ].contains(RoleService.instance.currentRole))
                      TextButton.icon(
                        onPressed: _canChangeSupplier ? _createSupplier : null,
                        icon: const Icon(Icons.person_add_alt),
                        label: const Text('Nouveau fournisseur'),
                      ),
                    if (_selectedSupplierId != null &&
                        RoleService.instance.hasPermission('purchases.manage'))
                      TextButton.icon(
                        onPressed: _editSupplier,
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('Modifier le fournisseur'),
                      ),
                    const SizedBox(height: AppTheme.spaceLarge),
                    DropdownButtonFormField<String>(
                      key: ValueKey(_selectedCurrency),
                      initialValue: _selectedCurrency,
                      decoration: const InputDecoration(
                        labelText: 'Devise',
                        prefixIcon: Icon(Icons.currency_exchange),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'CDF',
                          child: Text('CDF (franc congolais)'),
                        ),
                        DropdownMenuItem(
                          value: 'USD',
                          child: Text('USD (Dollar US)'),
                        ),
                      ],
                      onChanged: !_editing
                          ? null
                          : (v) => setState(() {
                                _currencySelected = true;
                                _selectedCurrency = v ?? 'CDF';
                              }),
                    ),
                    const SizedBox(height: AppTheme.spaceLarge),
                    DropdownButtonFormField<String>(
                      key: ValueKey(_selectedSiteId),
                      initialValue: _selectedSiteId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Site de réception',
                      ),
                      items: [
                        for (final site in _sites)
                          DropdownMenuItem(
                            value: site['id'] as String,
                            child: Text(site['name'] as String),
                          ),
                      ],
                      onChanged: !_editing || _sites.isEmpty
                          ? null
                          : (value) => setState(() => _selectSite(value)),
                    ),
                    if (_sites.isEmpty)
                      const Text('Aucun site de réception autorisé.'),
                    const SizedBox(height: AppTheme.spaceMedium),
                    DropdownButtonFormField<String>(
                      key: ValueKey((_selectedSiteId, _stockPurpose)),
                      initialValue: _destinations.contains(_stockPurpose)
                          ? _stockPurpose
                          : null,
                      decoration: const InputDecoration(
                        labelText: 'Destination du stock',
                      ),
                      items: [
                        for (final purpose in _destinations)
                          DropdownMenuItem(
                            value: purpose,
                            child: Text(
                              purpose == 'kitchen'
                                  ? 'Stock cuisine'
                                  : 'Stock de revente',
                            ),
                          ),
                      ],
                      onChanged: !_editing || _destinations.isEmpty
                          ? null
                          : (value) {
                              if (value != null) {
                                setState(() => _stockPurpose = value);
                              }
                            },
                    ),
                    const SizedBox(height: AppTheme.spaceLarge),
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: AppTheme.spaceSmall,
                      children: [
                        Text(
                          'Produits',
                          style: TextStyle(
                            fontSize: 13.sp,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _editing && _products.isNotEmpty
                              ? _addItem
                              : null,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Ajouter un produit'),
                        ),
                      ],
                    ),
                    if (_products.isEmpty && !_lookupFailed)
                      Text(
                        _selectedSupplierId == null
                            ? 'Sélectionnez un fournisseur pour afficher ses produits.'
                            : 'Aucun produit actif n’est rattaché à ce fournisseur.',
                      ),
                    if (_products.isEmpty && RoleService.instance.canEditPrices)
                      TextButton(
                        onPressed: !_editing
                            ? null
                            : () async {
                                await Navigator.pushNamed(
                                  context,
                                  '/product-catalog',
                                );
                                if (mounted) await _loadData();
                              },
                        child: const Text('Ouvrir le catalogue'),
                      ),
                    if (_products.isNotEmpty || !_editing)
                      for (final (index, item) in _items.indexed)
                        _buildItemRow(item, index),
                    if (_items.isNotEmpty &&
                        (_products.isNotEmpty || !_editing)) ...[
                      Divider(height: 3.h),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Total:',
                            style: TextStyle(
                              fontSize: 14.sp,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            '${_totalAmount.toStringAsFixed(2)} $_selectedCurrency',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontSize: 14.sp,
                              fontWeight: FontWeight.bold,
                              color: theme.primaryColor,
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: AppTheme.spaceLarge),
                    SizedBox(
                      width: double.infinity,
                      child: CustomPaint(
                        painter: _AttachmentBorder(theme.colorScheme.outline),
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: theme.colorScheme.onSurface,
                            padding: const EdgeInsets.all(AppTheme.spaceLarge),
                          ),
                          onPressed: _isSubmitting ? null : _selectProof,
                          icon: const Icon(Icons.attach_file),
                          label: Text(
                            _proof == null
                                ? 'Joindre la facture d’achat'
                                : 'Remplacer la facture',
                          ),
                        ),
                      ),
                    ),
                    if (_proof case final proof?) ...[
                      const SizedBox(height: AppTheme.spaceSmall),
                      Card(
                        color: theme.colorScheme.surfaceContainerHighest,
                        elevation: 0,
                        child: ListTile(
                          leading: Icon(
                            proof.extension?.toLowerCase() == 'pdf'
                                ? Icons.picture_as_pdf_outlined
                                : Icons.image_outlined,
                          ),
                          title: Tooltip(
                            message: proof.name,
                            child: Text(
                              proof.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          trailing: IconButton(
                            tooltip: 'Retirer la pièce jointe',
                            onPressed: _isSubmitting
                                ? null
                                : () => setState(() {
                                      _proof = null;
                                      if (_savedPurchaseId != null) {
                                        _formError = null;
                                      }
                                    }),
                            icon: const Icon(Icons.close),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: AppTheme.spaceMedium),
                    if (_formError != null)
                      Text(
                        _formError!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    const SizedBox(height: AppTheme.spaceMedium),
                    OverflowBar(
                      alignment: MainAxisAlignment.end,
                      spacing: AppTheme.spaceSmall,
                      overflowSpacing: AppTheme.spaceSmall,
                      children: [
                        TextButton(
                          onPressed: _isSubmitting
                              ? null
                              : () => Navigator.pop(context),
                          child: Text(
                            _savedPurchaseId == null ? 'Annuler' : 'Fermer',
                          ),
                        ),
                        FilledButton(
                          onPressed: _isSubmitting ||
                                  (_lookupFailed && _savedPurchaseId == null)
                              ? null
                              : _submit,
                          child: _isSubmitting
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(
                                  _savedPurchaseId == null
                                      ? 'Créer'
                                      : _proof == null
                                          ? 'Terminer'
                                          : 'Réessayer l’envoi',
                                ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildItemRow(_PurchaseItem item, int index) {
    final product =
        _products.where((row) => row['id'] == item.productId).firstOrNull;
    final stockUnit = product?['stock_unit'] as String?;
    final packaging = product?['inventory_packaging'] as Map?;
    final needsReconciliation =
        packaging != null && packaging['base_unit'] != stockUnit;
    final units = <String, int>{
      if (stockUnit != null) stockUnit: 1,
      if (packaging?['packages'] case final Map entries)
        for (final entry in entries.entries)
          entry.key as String: entry.value as int,
    };
    return Card(
      key: ObjectKey(item),
      margin: EdgeInsets.only(bottom: 1.h),
      child: Padding(
        padding: EdgeInsets.all(2.w),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => DropdownMenu<String>(
                      width: constraints.maxWidth,
                      initialSelection: item.productId,
                      enabled: _editing && _products.isNotEmpty,
                      enableFilter: true,
                      requestFocusOnTap: true,
                      label: const Text('Rechercher un produit'),
                      dropdownMenuEntries: [
                        for (final row in _products)
                          DropdownMenuEntry(
                            value: row['id'] as String,
                            label: row['name'] as String? ?? 'Sans nom',
                          ),
                      ],
                      onSelected: (value) {
                        final selected = _products
                            .where((row) => row['id'] == value)
                            .firstOrNull;
                        setState(() {
                          item.productId = value;
                          item.purchaseUnit =
                              selected?['stock_unit'] as String?;
                          item.packagingFactor = 1;
                        });
                      },
                    ),
                  ),
                ),
                SizedBox(width: 2.w),
                IconButton(
                  onPressed: _editing ? () => _removeItem(index) : null,
                  icon: Icon(
                    Icons.delete_outline,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  iconSize: 20,
                ),
              ],
            ),
            if (needsReconciliation)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppTheme.spaceSmall),
                child: Text('Unité de stock à rapprocher avant achat.'),
              )
            else if (units.isNotEmpty) ...[
              const SizedBox(height: AppTheme.spaceSmall),
              DropdownButtonFormField<String>(
                key: ValueKey(item.productId),
                initialValue: units.containsKey(item.purchaseUnit)
                    ? item.purchaseUnit
                    : stockUnit,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Unité d’achat'),
                items: [
                  for (final entry in units.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(
                        entry.key == stockUnit
                            ? entry.key
                            : '${entry.key} · ${entry.value} $stockUnit',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: !_editing
                    ? null
                    : (value) {
                        if (value == null) return;
                        setState(() {
                          item.purchaseUnit = value;
                          item.packagingFactor = units[value]!;
                        });
                      },
              ),
              if (item.quantity > 0)
                Padding(
                  padding: const EdgeInsets.only(top: AppTheme.spaceSmall),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'Quantité à réceptionner en stock : ${item.stockQuantity} $stockUnit',
                    ),
                  ),
                ),
            ],
            SizedBox(height: 1.h),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    enabled: _editing,
                    decoration: const InputDecoration(
                      labelText: 'Quantité',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.number,
                    initialValue:
                        item.quantity > 0 ? item.quantity.toString() : '',
                    onChanged: (v) {
                      setState(() {
                        item.quantity = int.tryParse(v) ?? 0;
                      });
                    },
                  ),
                ),
                SizedBox(width: 2.w),
                Expanded(
                  child: TextFormField(
                    enabled: _editing,
                    decoration: const InputDecoration(
                      labelText: 'Coût par unité d’achat',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.number,
                    initialValue:
                        item.unitCost > 0 ? item.unitCost.toString() : '',
                    onChanged: (v) {
                      setState(() {
                        item.unitCost =
                            double.tryParse(v.replaceAll(',', '.')) ?? 0;
                      });
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PurchaseItem {
  String? productId;
  String? purchaseUnit;
  int packagingFactor = 1;
  int quantity = 0;
  int get stockQuantity => quantity * packagingFactor;
  double unitCost = 0;
}

class _AttachmentBorder extends CustomPainter {
  const _AttachmentBorder(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final border = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      const Radius.circular(AppTheme.fieldRadius),
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke;
    final path = Path()..addRRect(border);
    for (final metric in path.computeMetrics()) {
      for (var start = 0.0; start < metric.length; start += 9) {
        canvas.drawPath(
          metric.extractPath(start, (start + 5).clamp(0.0, metric.length)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_AttachmentBorder oldDelegate) =>
      oldDelegate.color != color;
}
