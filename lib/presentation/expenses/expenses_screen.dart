import '../cash_sessions/cash_sessions.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
import 'widgets/expense_payment_dialog.dart';
import '../../widgets/custom_bottom_bar.dart';
import 'package:sizer/sizer.dart';
import '../../services/expense_service.dart';
import '../../services/role_service.dart';
import '../../services/personnel_service.dart';
import '../personnel/personnel_screen.dart';
import '../../theme/app_theme.dart';

enum ExpenseQueue { approval, personnelPayment }

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, this.queue});

  final ExpenseQueue? queue;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen>
    with TickerProviderStateMixin {
  late TabController _tabController;
  final _expenseService = ExpenseService.instance;
  final _roleService = RoleService.instance;

  List<Map<String, dynamic>> _myExpenses = [];
  List<Map<String, dynamic>> _pendingApprovals = [];
  List<Map<String, dynamic>> _pendingPayments = [];
  List<Map<String, dynamic>> _history = [];
  bool _loading = true;
  bool _siteCashOpen = false;
  Map<String, String> _beneficiaries = {};
  Map<String, String> _requesters = {};
  Set<String> _cashHandoffs = {};

  @override
  void initState() {
    super.initState();
    final initialIndex = switch (widget.queue) {
      ExpenseQueue.approval when _roleService.canApproveExpenses => 1,
      ExpenseQueue.personnelPayment when _roleService.canPayExpenses =>
        _roleService.canApproveExpenses ? 2 : 1,
      _ => 0,
    };
    _tabController = TabController(
      length: _getTabCount(),
      initialIndex: initialIndex,
      vsync: this,
    );
    _loadData();
  }

  int _getTabCount() {
    if (_roleService.canApproveExpenses && _roleService.canPayExpenses) {
      return 4;
    }
    if (_roleService.canApproveExpenses || _roleService.canPayExpenses) {
      return 3;
    }
    return 2;
  }

  List<Tab> _getTabs() {
    final tabs = <Tab>[const Tab(text: 'Mes Demandes')];
    if (_roleService.canApproveExpenses) {
      tabs.add(const Tab(text: 'En Attente'));
    }
    if (_roleService.canPayExpenses) {
      tabs.add(const Tab(text: 'À Payer'));
    }
    tabs.add(const Tab(text: 'Historique'));
    return tabs;
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    if (_isCashier) {
      final open = await CashSessions.canOperate();
      if (!mounted) return;
      _siteCashOpen = open;
    }
    try {
      _myExpenses = await _expenseService.getExpenses(own: true);
      if (_roleService.canApproveExpenses) {
        _pendingApprovals = await _expenseService.getPendingApprovals();
      }
      if (_roleService.canPayExpenses) {
        _pendingPayments = await _expenseService.getPendingPayments();
        if (widget.queue == ExpenseQueue.personnelPayment) {
          _pendingPayments = _pendingPayments.where(_requiresCashier).toList();
        }
      }
      _history = await _expenseService.getExpenses(terminal: true);
      final routing = await _expenseService.getExpenseRouting({
        for (final expense in [
          ..._myExpenses,
          ..._pendingApprovals,
          ..._pendingPayments,
          ..._history,
        ])
          expense['id'] as String,
      }).onError((_, __) => []);
      _requesters = {
        for (final row in routing)
          if (row['full_name'] is String)
            row['expense_id'] as String: row['full_name'] as String,
      };
      _cashHandoffs = {
        for (final row in routing)
          if (row['cash_handoff'] == true) row['expense_id'] as String,
      };
      final personnel = {
        for (final expense in [
          ..._myExpenses,
          ..._pendingApprovals,
          ..._pendingPayments,
          ..._history,
        ])
          if (_requiresCashier(expense)) expense['id'] as String,
      }.toList();
      try {
        _beneficiaries = await _expenseService.personnelBeneficiaries(
          personnel,
        );
      } catch (_) {
        _beneficiaries = {};
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Impossible de terminer l’opération. Réessayez.',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Dépenses'),
        actions: [
          if (const [
            UserRole.admin,
            UserRole.comptable,
          ].contains(_roleService.currentRole))
            IconButton(
              tooltip: 'Personnel',
              icon: const Icon(Icons.badge_outlined),
              onPressed: () async {
                await Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const PersonnelScreen()),
                );
                if (mounted) await _loadData();
              },
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: _getTabs(),
          isScrollable: true,
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(controller: _tabController, children: _getTabViews()),
      bottomNavigationBar: const CustomBottomBar(currentIndex: -1),
      floatingActionButton:
          !_roleService.hasPermission('finance.expenses.request')
              ? null
              : FloatingActionButton.extended(
                  onPressed: _showCreateExpenseDialog,
                  icon: const Icon(Icons.add),
                  label: const Text('Nouvelle dépense'),
                ),
    );
  }

  List<Widget> _getTabViews() {
    final views = <Widget>[_buildExpenseList(_myExpenses, 'my')];
    if (_roleService.canApproveExpenses) {
      views.add(_buildExpenseList(_pendingApprovals, 'approval'));
    }
    if (_roleService.canPayExpenses) {
      views.add(_buildExpenseList(_pendingPayments, 'payment'));
    }
    views.add(_buildExpenseList(_history, 'history'));
    return views;
  }

  Widget _buildExpenseList(List<Map<String, dynamic>> expenses, String type) {
    if (expenses.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.receipt_long, size: 48.sp, color: Colors.grey[400]),
            SizedBox(height: 2.h),
            Text(
              'Aucune dépense',
              style: TextStyle(fontSize: 14.sp, color: Colors.grey[600]),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(
          2.w,
          2.w,
          2.w,
          88 + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: expenses.length,
        itemBuilder: (context, index) =>
            _buildExpenseCard(expenses[index], type),
      ),
    );
  }

  Future<void> _openPersonnelDetails(String expenseId) async {
    final service = PersonnelService();
    try {
      final detail = await service.paymentDetails(expenseId);
      if (!mounted) return;
      if (detail == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Aucune fiche RH liée à cette dépense.'),
          ),
        );
        return;
      }
      final employee = detail['personnel_employees'] as Map;
      final category = detail['personnel_payment_categories'] as Map;
      final openProof = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Détail du paiement RH'),
          content: Text(
            "${employee['full_name']} · ${employee['employee_code']}\n${category['label']}",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Fermer'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Ouvrir le justificatif'),
            ),
          ],
        ),
      );
      if (openProof != true) return;
      final url = await service.proofUrl(detail['proof_path'] as String);
      if (!await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      )) {
        throw StateError('Justificatif indisponible');
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Le détail RH ou son justificatif est indisponible.'),
          ),
        );
      }
    }
  }

  Widget _buildExpenseCard(Map<String, dynamic> expense, String type) {
    final status = expense['status'] as String? ?? 'draft';
    final amount = (expense['amount'] as num?)?.toDouble() ?? 0;
    final currency = expense['currency'] as String? ?? 'CDF';
    final description = expense['description'] as String? ?? '';
    final category = expense['category'] as String? ?? '';
    final createdAt = expense['created_at'] as String? ?? '';
    final requester = expense['user_profiles'] as Map<String, dynamic>?;
    final requesterName = _requiresCashier(expense)
        ? _beneficiaries[expense['id']] ?? 'Bénéficiaire RH indisponible'
        : _requesters[expense['id']] ??
            requester?['full_name'] as String? ??
            'Demandeur non renseigné';

    return Card(
      margin: EdgeInsets.only(bottom: 1.5.h),
      elevation: 2,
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
                    description,
                    style: TextStyle(
                      fontSize: 12.sp,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                _buildStatusBadge(_cashHandoffs.contains(expense['id']) &&
                        (status == 'pending_payment' || status == 'approved')
                    ? 'cash_handoff'
                    : status),
              ],
            ),
            SizedBox(height: 1.h),
            Row(
              children: [
                Icon(Icons.category, size: 12.sp, color: Colors.grey[600]),
                SizedBox(width: 1.w),
                Text(
                  category,
                  style: TextStyle(fontSize: 10.sp, color: Colors.grey[600]),
                ),
              ],
            ),
            if (category == 'Personnel' &&
                const [
                  UserRole.admin,
                  UserRole.comptable,
                ].contains(_roleService.currentRole))
              TextButton.icon(
                onPressed: () => _openPersonnelDetails(expense['id'] as String),
                icon: const Icon(Icons.badge_outlined),
                label: const Text('Détail RH'),
              ),
            SizedBox(height: 0.5.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${NumberFormat.decimalPatternDigits(locale: 'fr', decimalDigits: currency == 'USD' ? 2 : 0).format(amount)} $currency',
                  style: TextStyle(
                    fontSize: 14.sp,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                Flexible(
                  child: Text(
                    requesterName,
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 10.sp, color: Colors.grey[600]),
                  ),
                ),
              ],
            ),
            SizedBox(height: 0.5.h),
            Text(
              _formatDate(createdAt),
              style: TextStyle(fontSize: 9.sp, color: Colors.grey[500]),
            ),
            if (type == 'approval') ...[
              SizedBox(height: 1.h),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () => _showRejectDialog(expense['id']),
                    icon: const Icon(Icons.close, color: Colors.red),
                    label: const Text(
                      'Rejeter',
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
                  SizedBox(width: 2.w),
                  ElevatedButton.icon(
                    onPressed: () => _approveExpense(expense['id']),
                    icon: const Icon(Icons.check),
                    label: const Text('Approuver'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.loliexpressRed,
                    ),
                  ),
                ],
              ),
            ],
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: () => _showActivity(expense['id'] as String),
                icon: const Icon(Icons.history_outlined),
                label: const Text('Voir l’historique'),
              ),
            ),
            if (type == 'payment' &&
                expense['approved_by'] != null &&
                (_isCashier ||
                    _canSettle && !_cashHandoffs.contains(expense['id']))) ...[
              SizedBox(height: 1.h),
              if (_isCashier && !_siteCashOpen)
                const Text(
                  'Décaissement disponible après ouverture de caisse approuvée.',
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FilledButton.icon(
                    onPressed: _isCashier && !_siteCashOpen
                        ? null
                        : () => _markAsPaid(expense),
                    icon: const Icon(Icons.payment_outlined),
                    label: Text(
                      _isCashier
                          ? 'Confirmer le décaissement'
                          : 'Régler ou transmettre en caisse',
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color color;
    String label;
    switch (status) {
      case 'draft':
        color = Colors.grey;
        label = 'Brouillon';
        break;
      case 'pending_approval':
        color = Colors.orange;
        label = 'En attente';
        break;
      case 'pending_payment':
        color = Colors.blue;
        label = 'Approuvé';
        break;
      case 'cash_handoff':
        color = Colors.blue;
        label = 'À décaisser';
        break;
      case 'approved':
        color = Colors.blue;
        label = 'Approuvé';
        break;
      case 'rejected':
        color = Colors.red;
        label = 'Rejeté';
        break;
      case 'paid':
        color = Colors.green;
        label = 'Payé';
        break;
      case 'executed':
        color = Colors.green;
        label = 'Comptabilisé';
        break;
      default:
        color = Colors.grey;
        label = status;
    }

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 2.w, vertical: 0.5.h),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 9.sp,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  String _formatDate(String isoDate) {
    if (isoDate.isEmpty) return '';
    try {
      final date = DateTime.parse(isoDate);
      return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
    } catch (_) {
      return isoDate;
    }
  }

  Future<void> _approveExpense(String id) async {
    try {
      await _expenseService.approveExpense(id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Dépense approuvée'),
            backgroundColor: Colors.green,
          ),
        );
      }
      _loadData();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Impossible de terminer l’opération. Réessayez.',
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  bool get _isCashier =>
      _roleService.hasPermission('finance.expenses.pay_site_cash') &&
      !_roleService.hasPermission('fx.rates.manage');

  bool _requiresCashier(Map<String, dynamic> expense) =>
      expense['category']?.toString().trim().toLowerCase() == 'personnel';

  bool get _canSettle => _roleService.hasPermission('finance.expenses.settle');

  Future<void> _markAsPaid(Map<String, dynamic> expense) async {
    if (!_isCashier && !_canSettle) return;
    if (!_isCashier) {
      final cash = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Mode de règlement'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Banque ou Mobile Money'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Transmettre en caisse'),
            ),
          ],
        ),
      );
      if (!mounted || cash == null) return;
      if (cash) {
        await _transmitToCashier(expense);
        return;
      }
    }

    if (_isCashier && !await CashSessions.canOperate()) {
      if (mounted) {
        setState(() => _siteCashOpen = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Une ouverture de caisse approuvée est nécessaire pour décaisser.',
            ),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    final paid = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ExpensePaymentDialog(
        expenseId: expense['id'] as String,
        currency: expense['currency'] as String,
        amount: expense['amount'] as num,
        service: _expenseService,
        requireCashCount: _isCashier,
        nonCashOnly: !_isCashier,
      ),
    );
    if (!mounted || paid != true) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Le paiement a été enregistré.')),
    );
    await _loadData();
  }

  Future<void> _transmitToCashier(Map<String, dynamic> expense) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _expenseService.authorizePersonnelCashPayment(
        expense['id'] as String,
      );
      if (!mounted) return;
      messenger.showSnackBar(
        const SnackBar(content: Text('Demande transmise à la caisse du site.')),
      );
      await _loadData();
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'Transmission impossible. Vérifiez l’approbation et le site de la dépense.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _showActivity(String id) async {
    final activity = _expenseService.getExpenseHistory(id);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Historique de la dépense'),
        scrollable: true,
        content: SizedBox(
          width: 360,
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: activity,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text('Impossible de charger l’historique.');
              }
              final rows = snapshot.data;
              if (rows == null) return const LinearProgressIndicator();
              if (rows.isEmpty) {
                return const Text('Aucune activité enregistrée.');
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final row in rows)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(switch (row['action']) {
                        'submitted' => 'Demande soumise',
                        'approved' => 'Demande approuvée',
                        'rejected' => 'Demande rejetée',
                        'paid' => 'Paiement enregistré',
                        'executed' => 'Dépense exécutée',
                        _ => row['action'].toString(),
                      }),
                      subtitle: Text(
                        [
                          row['actor_name'] ?? 'Utilisateur non renseigné',
                          if (DateTime.tryParse(
                            row['created_at']?.toString() ?? '',
                          )
                              case final timestamp?)
                            DateFormat(
                              'dd/MM/yyyy HH:mm',
                            ).format(timestamp.toLocal()),
                          if (row['comment'] case final String comment) comment,
                        ].join(' · '),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  void _showRejectDialog(String id) {
    final reasonController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rejeter la dépense'),
        content: TextField(
          controller: reasonController,
          decoration: const InputDecoration(
            labelText: 'Raison du rejet',
            border: OutlineInputBorder(),
          ),
          maxLines: 3,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () async {
              if (reasonController.text.isEmpty) return;
              Navigator.pop(ctx);
              try {
                await _expenseService.rejectExpense(
                  id,
                  reason: reasonController.text,
                );
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Dépense rejetée'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                }
                _loadData();
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text(
                        'Impossible de terminer l’opération. Réessayez.',
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Rejeter'),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreateExpenseDialog() async {
    final categories = <Map<String, dynamic>>[];
    try {
      categories.addAll(await _expenseService.getCategories());
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Catégories indisponibles. Réessayez.')),
        );
      }
      return;
    }
    if (!mounted) return;
    String? categoryId;
    bool submitting = false;
    var descriptionInput = '';
    var amountInput = '';
    var beneficiaryInput = '';
    String currency = 'CDF';
    String urgency = 'normal';

    await showModalBottomSheet(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) => Padding(
          padding: EdgeInsets.only(
            left: 4.w,
            right: 4.w,
            top: 3.h,
            bottom: MediaQuery.viewInsetsOf(context).bottom +
                MediaQuery.viewPaddingOf(context).bottom +
                16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Nouvelle demande de dépense',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      SizedBox(height: 2.h),
                      if (categories.isEmpty)
                        const ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.info_outline),
                          title: Text('Aucune catégorie de dépense disponible'),
                          subtitle: Text(
                            'Demandez à un responsable de créer une catégorie avant de soumettre la demande.',
                          ),
                        ),
                      DropdownButtonFormField<String>(
                        key: ValueKey(categoryId),
                        initialValue: categoryId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Catégorie',
                        ),
                        items: categories
                            .map(
                              (category) => DropdownMenuItem(
                                value: category['id'] as String,
                                child: Text(category['label'] as String),
                              ),
                            )
                            .toList(),
                        onChanged: submitting
                            ? null
                            : (value) =>
                                setModalState(() => categoryId = value),
                      ),
                      if (RoleService.instance.hasPermission(
                        'categories.create',
                      ))
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton.icon(
                            icon: const Icon(Icons.add),
                            label: const Text('Créer une catégorie'),
                            onPressed: submitting
                                ? null
                                : () async {
                                    var label = '';
                                    final value = await showDialog<String>(
                                      context: context,
                                      builder: (dialog) => AlertDialog(
                                        title: const Text('Nouvelle catégorie'),
                                        content: TextField(
                                          maxLength: 100,
                                          decoration: const InputDecoration(
                                            labelText: 'Nom de la catégorie',
                                            counterText: '',
                                          ),
                                          onChanged: (input) =>
                                              label = input.trim(),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(dialog),
                                            child: const Text('Annuler'),
                                          ),
                                          FilledButton(
                                            onPressed: () =>
                                                Navigator.pop(dialog, label),
                                            child: const Text('Créer'),
                                          ),
                                        ],
                                      ),
                                    );
                                    if (value == null ||
                                        value.isEmpty ||
                                        !context.mounted) {
                                      return;
                                    }
                                    setModalState(() => submitting = true);
                                    try {
                                      final id = await _expenseService
                                          .createCategory(value);
                                      final updated =
                                          await _expenseService.getCategories();
                                      if (context.mounted) {
                                        setModalState(() {
                                          categories
                                            ..clear()
                                            ..addAll(updated);
                                          categoryId = id;
                                          submitting = false;
                                        });
                                      }
                                    } catch (_) {
                                      if (context.mounted) {
                                        setModalState(() => submitting = false);
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                              'Création de la catégorie impossible.',
                                            ),
                                          ),
                                        );
                                      }
                                    }
                                  },
                          ),
                        ),
                      SizedBox(height: 1.5.h),
                      TextField(
                        onChanged: (value) => descriptionInput = value,
                        decoration: const InputDecoration(
                          labelText: 'Description',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.description),
                        ),
                        maxLines: 2,
                      ),
                      SizedBox(height: 1.5.h),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextField(
                              onChanged: (value) => amountInput = value,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Montant',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          SizedBox(width: 2.w),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: currency,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: 'CDF',
                                  child: Text('CDF'),
                                ),
                                DropdownMenuItem(
                                  value: 'USD',
                                  child: Text('USD'),
                                ),
                              ],
                              onChanged: (v) =>
                                  setModalState(() => currency = v ?? 'CDF'),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: 1.5.h),
                      TextField(
                        onChanged: (value) => beneficiaryInput = value,
                        decoration: const InputDecoration(
                          labelText: 'Bénéficiaire (optionnel)',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.person),
                        ),
                      ),
                      SizedBox(height: 1.5.h),
                      DropdownButtonFormField<String>(
                        initialValue: urgency,
                        decoration: const InputDecoration(
                          labelText: 'Urgence',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.priority_high),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'low', child: Text('Basse')),
                          DropdownMenuItem(
                            value: 'normal',
                            child: Text('Normale'),
                          ),
                          DropdownMenuItem(value: 'high', child: Text('Haute')),
                          DropdownMenuItem(
                            value: 'urgent',
                            child: Text('Urgente'),
                          ),
                        ],
                        onChanged: (v) =>
                            setModalState(() => urgency = v ?? 'normal'),
                      ),
                      SizedBox(height: 2.h),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: submitting
                    ? null
                    : () async {
                        final amount = double.tryParse(
                          amountInput.trim().replaceAll(',', '.'),
                        );
                        if (categoryId == null ||
                            descriptionInput.trim().isEmpty ||
                            amount == null ||
                            !amount.isFinite ||
                            amount <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Choisissez une catégorie et saisissez une description et un montant positif.',
                              ),
                            ),
                          );
                          return;
                        }
                        final messenger = ScaffoldMessenger.of(context);
                        setModalState(() => submitting = true);
                        try {
                          await _expenseService.createExpenseRequest(
                            categoryId: categoryId!,
                            description: descriptionInput,
                            amount: amount,
                            currency: currency,
                            beneficiary: beneficiaryInput,
                            urgency: urgency,
                          );
                          if (!context.mounted) return;
                          Navigator.pop(ctx);
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Demande soumise pour approbation.',
                              ),
                            ),
                          );
                          _loadData();
                        } catch (_) {
                          if (context.mounted) {
                            setModalState(() => submitting = false);
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Envoi impossible. Vérifiez les données et réessayez.',
                                ),
                              ),
                            );
                          }
                        }
                      },
                icon: const Icon(Icons.send_outlined),
                label: Text(submitting ? 'Envoi…' : 'Soumettre la demande'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
