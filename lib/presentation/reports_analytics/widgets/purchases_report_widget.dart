import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import 'package:sizer/sizer.dart';

import '../../../services/purchase_service.dart';
import '../../../models/report_period.dart';
import '../../../models/report_format.dart';
import 'chart_widget.dart';

class PurchasesReportWidget extends StatefulWidget {
  const PurchasesReportWidget(
      {super.key, required this.period, required this.currency});

  final ReportPeriod period;
  final String currency;

  @override
  State<PurchasesReportWidget> createState() => _PurchasesReportWidgetState();
}

class _PurchasesReportWidgetState extends State<PurchasesReportWidget> {
  bool _isLoading = true;
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _purchases = [];
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final purchases = <Map<String, dynamic>>[];
      for (var offset = 0;; offset += 500) {
        final page = await PurchaseService.instance.getPurchases(
          period: widget.period,
          currency: widget.currency,
          offset: offset,
          limit: 500,
        );
        purchases.addAll(page.where((row) => row['status'] != 'cancelled'));
        if (page.length < 500) break;
      }
      final stats = {
        'total': purchases.fold<int>(
                0,
                (total, row) =>
                    total + ((row['total_amount'] as num) * 100).round()) /
            100,
        'pending': purchases
            .where((row) =>
                row['status'] == 'pending' || row['status'] == 'partial')
            .length,
        'received':
            purchases.where((row) => row['status'] == 'received').length,
      };
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _purchases = purchases;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString();
        _isLoading = false;
      });
    }
  }

  Map<String, double> _getTopSuppliers() {
    final Map<String, double> supplierTotals = {};
    for (final purchase in _purchases) {
      final supplier = purchase['suppliers'] as Map<String, dynamic>?;
      final name = supplier?['company_name'] ?? 'Inconnu';
      final amount = (purchase['total_amount'] as num?)?.toDouble() ?? 0;
      supplierTotals[name] = (supplierTotals[name] ?? 0) + amount;
    }

    final sorted = supplierTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Map.fromEntries(sorted.take(5));
  }

  Map<String, double> _getMonthlyTrend() {
    final Map<String, double> monthly = {};
    final months = [
      'Jan',
      'Fév',
      'Mar',
      'Avr',
      'Mai',
      'Jun',
      'Jul',
      'Aoû',
      'Sep',
      'Oct',
      'Nov',
      'Déc'
    ];

    for (final purchase in _purchases) {
      final createdAt = purchase['purchase_date'] as String?;
      if (createdAt != null) {
        try {
          final date = DateTime.parse(createdAt);
          final key = '${months[date.month - 1]} ${date.year}';
          final amount = (purchase['total_amount'] as num?)?.toDouble() ?? 0;
          monthly[key] = (monthly[key] ?? 0) + amount;
        } catch (_) {}
      }
    }

    return monthly;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline,
                color: Theme.of(context).colorScheme.error, size: 48),
            SizedBox(height: 1.h),
            Text('Erreur: $_errorMessage', textAlign: TextAlign.center),
            SizedBox(height: 1.h),
            ElevatedButton(
                onPressed: _loadData, child: const Text('Réessayer')),
          ],
        ),
      );
    }

    if (_stats == null) {
      return const Center(child: Text('Aucune donnée disponible'));
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTotalCards(),
            SizedBox(height: 2.h),
            _buildStatusBreakdown(),
            SizedBox(height: 2.h),
            _buildTopSuppliers(),
            SizedBox(height: 2.h),
            _buildMonthlyTrend(),
          ],
        ),
      ),
    );
  }

  Widget _buildTotalCards() => _StatCard(
        title: 'Achats · ${widget.currency}',
        value: ReportFormat.money(_stats!['total'] as num?, widget.currency),
        icon: Icons.shopping_bag_outlined,
        color: Theme.of(context).colorScheme.onSurface,
      );

  Widget _buildStatusBreakdown() {
    final pending = (_stats!['pending'] as num?)?.toInt() ?? 0;
    final received = (_stats!['received'] as num?)?.toInt() ?? 0;
    final total = pending + received;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Répartition par statut',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            SizedBox(height: 2.h),
            if (total > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: received / total,
                  backgroundColor:
                      Theme.of(context).colorScheme.surfaceContainerHighest,
                  valueColor:
                      AlwaysStoppedAnimation<Color>(AppTheme.positive(context)),
                  minHeight: 12,
                ),
              ),
              SizedBox(height: 1.5.h),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _StatusChip(
                  label: 'En attente',
                  count: pending,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                _StatusChip(
                  label: 'Reçus',
                  count: received,
                  color: AppTheme.positive(context),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopSuppliers() => ChartWidget(
        title: 'Principaux fournisseurs',
        currency: widget.currency,
        data: [
          for (final row in _getTopSuppliers().entries)
            {'label': row.key, 'amount': row.value},
        ],
      );

  Widget _buildMonthlyTrend() => ChartWidget(
        title: 'Achats par mois',
        currency: widget.currency,
        data: [
          for (final row in _getMonthlyTrend().entries)
            {'label': row.key, 'amount': row.value},
        ],
      );
}

class _StatCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color color;

  const _StatCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 20),
                SizedBox(width: 2.w),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                        fontSize: 10.sp,
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            SizedBox(height: 1.h),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value,
                  maxLines: 1,
                  softWrap: false,
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(color: color)),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final int count;
  final Color color;

  const _StatusChip({
    required this.label,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          padding: EdgeInsets.symmetric(horizontal: 3.w, vertical: 0.8.h),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              fontSize: 16.sp,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ),
        SizedBox(height: 0.5.h),
        Text(
          label,
          style: TextStyle(
              fontSize: 10.sp,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
