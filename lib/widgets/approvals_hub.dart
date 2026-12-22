import '../presentation/stock_sessions/inter_site_stock_requests.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../presentation/cash_sessions/cash_sessions.dart';
import '../presentation/cod_cash/cod_cash.dart';
import '../presentation/customer_management/widgets/customer_pricing.dart';
import '../presentation/stock_sessions/stock_sessions.dart';
import '../presentation/expenses/expenses_screen.dart';
import '../services/expense_service.dart';
import '../presentation/vault_transfers/inter_site_transfers.dart';
import '../presentation/vault_transfers/vault_transfers.dart';
import '../services/role_service.dart';
import 'forex_review.dart';
import 'master_change_workflow.dart';
import 'workspace_action_card.dart';

String _hubTitle() {
  final roles = RoleService.instance;
  return roles.hasPermission('finance.expenses.pay_site_cash') &&
          !roles.canApproveExpenses &&
          !MasterChanges.canReview &&
          !roles.hasPermission('finance.reports')
      ? 'À traiter'
      : 'Approbations';
}

class ApprovalsWorkspaceCard extends StatefulWidget {
  const ApprovalsWorkspaceCard({super.key});

  @override
  State<ApprovalsWorkspaceCard> createState() => _ApprovalsWorkspaceCardState();
}

class _ApprovalsWorkspaceCardState extends State<ApprovalsWorkspaceCard> {
  late final _decisionRoles = Future.wait(
    ['comptable', 'manager', 'admin'].map(VaultTransfers.hasRole),
  );

  @override
  Widget build(BuildContext context) {
    final roles = RoleService.instance;
    return FutureBuilder<List<bool>>(
      future: _decisionRoles,
      builder: (context, snapshot) {
        if (!MasterChanges.canReview &&
            !roles.canApproveExpenses &&
            !roles.hasPermission('finance.expenses.pay_site_cash') &&
            snapshot.data?.any((matches) => matches) != true) {
          return const SizedBox.shrink();
        }
        return WorkspaceActionCard(
          label: _hubTitle(),
          icon: const Icon(Icons.fact_check_outlined),
          onPressed: () => Navigator.of(
            context,
          ).push<void>(MaterialPageRoute(builder: (_) => const ApprovalsHub())),
        );
      },
    );
  }
}

typedef _Queue = ({
  String label,
  Widget screen,
  Future<List<dynamic>> Function() load,
});

class ApprovalsHub extends StatefulWidget {
  const ApprovalsHub({super.key});

  @override
  State<ApprovalsHub> createState() => _ApprovalsHubState();
}

class _ApprovalsHubState extends State<ApprovalsHub> {
  SupabaseClient get _db => Supabase.instance.client;
  late Future<List<(_Queue, int?)>> _items = _load();

  Future<List<(_Queue, int?)>> _load() async {
    final values = await Future.wait(
      ['comptable', 'manager', 'admin'].map(VaultTransfers.hasRole),
    );
    final accountant = values[0];
    final manager = values[1] || values[2];
    final roles = RoleService.instance;
    final cashier = roles.hasPermission('finance.expenses.pay_site_cash') &&
        await VaultTransfers.hasRole('cashier');
    final site = cashier ? await CashSessions.assignedSite() : null;
    final actions = <_Queue>[
      if (cashier && site != null) ...[
        (
          label: 'Remises cash COD',
          screen: const CodCash(mode: CodCashMode.cashier),
          load: () => _db
              .from('cod_cash_sessions')
              .select('id')
              .eq('warehouse_id', site)
              .eq('status', 'awaiting_handoff'),
        ),
        (
          label: 'Transferts inter-sites · à recevoir',
          screen: const InterSiteTransfers(),
          load: () => _db
              .from('daily_cash_transfers')
              .select('id')
              .eq('kind', 'inter_sites')
              .eq('destination_site', site)
              .eq('status', 'approved'),
        ),
      ],
      if (MasterChanges.canReview)
        (
          label: 'Demandes de modification',
          screen: const MasterChangeReviewPage(),
          load: () async => List<dynamic>.from(
                await _db.rpc('list_master_record_changes') as List,
              ),
        ),
      if (roles.canApproveExpenses)
        (
          label: 'Demandes de dépense',
          screen: const ExpensesScreen(queue: ExpenseQueue.approval),
          load: ExpenseService.instance.getPendingApprovals,
        ),
      if (cashier)
        (
          label: 'Paiements du personnel · à décaisser',
          screen: const ExpensesScreen(queue: ExpenseQueue.personnelPayment),
          load: () async => (await ExpenseService.instance.getPendingPayments())
              .where(
                (expense) =>
                    expense['category']?.toString().trim().toLowerCase() ==
                    'personnel',
              )
              .toList(),
        ),
      if (accountant || manager) ...[
        (
          label: 'Caisse · ouverture et clôture',
          screen: const CashSessions(review: true),
          load: () => _sessions('cash'),
        ),
        (
          label: 'Stock · ouverture et clôture',
          screen: const StockSessions(review: true),
          load: () => _sessions('stock'),
        ),
      ],
      if (accountant)
        (
          label: 'Déclarations et remises COD',
          screen: const CodCash(mode: CodCashMode.accountant),
          load: () => _db
              .from('cod_cash_sessions')
              .select('id')
              .eq('status', 'pending_approval'),
        ),
      if (accountant || manager)
        (
          label: 'Coffre et banque',
          screen: const VaultTransfers(),
          load: () async {
            final rows = await Future.wait([
              _db
                  .from('daily_cash_transfers')
                  .select('id')
                  .eq('status', 'pending_approval')
                  .inFilter('kind', ['coffre', 'banque']),
              if (manager)
                _db
                    .from('central_vault_outflows')
                    .select('id')
                    .eq('status', 'pending_approval'),
            ]);
            return rows.expand((row) => row).toList();
          },
        ),
      if (accountant || manager)
        (
          label: 'Transferts inter-sites',
          screen: const InterSiteTransfers(),
          load: () => _db
              .from('daily_cash_transfers')
              .select('id')
              .eq('kind', 'inter_sites')
              .eq('status', 'pending_approval'),
        ),
      if (accountant || manager)
        (
          label: 'Transferts inter-sites de stock',
          screen: const InterSiteStockRequests(),
          load: () => _db
              .from('inter_site_stock_requests')
              .select('id')
              .eq('status', 'pending')
        ),
      if (manager)
        (
          label: 'Tarifs négociés',
          screen: const PricingReviewQueue(),
          load: () async =>
              await _db.rpc('list_pending_customer_pricing_proposals') as List,
        ),
      if (RoleService.instance.hasPermission('fx.requests.review') ||
          RoleService.instance.hasPermission('finance.fx_report'))
        (
          label: 'Demandes de change',
          screen: ForexReview(
            readOnly: !RoleService.instance.hasPermission('fx.requests.review'),
          ),
          load: () => _db
              .from('forex_cash_requests')
              .select('id')
              .isFilter('executed_at', null)
              .isFilter('rejected_at', null),
        ),
    ];
    return Future.wait(
      actions.map((queue) async {
        try {
          return (queue, (await queue.load()).length);
        } catch (_) {
          return (queue, null);
        }
      }),
    );
  }

  Future<List<dynamic>> _sessions(String kind) =>
      _db.from('daily_control_sessions').select('id').eq('kind', kind).inFilter(
        'status',
        ['pending_opening_approval', 'pending_closing_approval'],
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(_hubTitle())),
        body: SafeArea(
          child: FutureBuilder<List<(_Queue, int?)>>(
            future: _items,
            builder: (context, snapshot) {
              final rows = snapshot.data;
              if (rows == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (rows.isEmpty) {
                return const Center(
                  child: Text('Aucune file dans votre périmètre.'),
                );
              }
              return ListView(
                children: [
                  for (final (queue, count) in rows)
                    ListTile(
                      title: Text(queue.label),
                      trailing: Chip(label: Text(count?.toString() ?? '—')),
                      onTap: () async {
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute(builder: (_) => queue.screen),
                        );
                        if (mounted) {
                          setState(() {
                            _items = _load();
                          });
                        }
                      },
                    ),
                ],
              );
            },
          ),
        ),
      );
}
