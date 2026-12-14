import 'package:flutter/material.dart';

import '../../../widgets/screen_state_view.dart';
import 'package:intl/intl.dart';

import '../../../services/inventory_service.dart';

class MovementsViewWidget extends StatefulWidget {
  const MovementsViewWidget({super.key, required this.warehouseId});

  final String? warehouseId;

  @override
  State<MovementsViewWidget> createState() => _MovementsViewWidgetState();
}

class _MovementsViewWidgetState extends State<MovementsViewWidget> {
  late Future<List<Map<String, dynamic>>> _movements = _fetch();

  Future<List<Map<String, dynamic>>> _fetch() => InventoryService.instance
      .getStockMovements(warehouseId: widget.warehouseId);

  Future<void> _refresh() async {
    final movements = _fetch();
    setState(() => _movements = movements);
    try {
      await movements;
    } catch (_) {
      // FutureBuilder displays the failure.
    }
  }

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<List<Map<String, dynamic>>>(
        future: _movements,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ScreenStateView.error(
              message: 'Impossible de charger les mouvements.',
              onAction: _refresh,
            );
          }
          final rows = snapshot.data ?? [];
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(
                  bottom: 88 + MediaQuery.paddingOf(context).bottom),
              children: [
                if (rows.isEmpty)
                  ScreenStateView(
                    icon: Icons.swap_horiz,
                    message: 'Aucun mouvement enregistré.',
                    actionLabel: 'Actualiser',
                    onAction: _refresh,
                  ),
                for (final row in rows) _movementTile(row),
              ],
            ),
          );
        },
      );

  Widget _movementTile(Map<String, dynamic> row) {
    final date =
        DateTime.tryParse(row['created_at'] as String? ?? '')?.toLocal();
    final type = switch (row['movement_type']) {
      'in' => 'Entrée',
      'out' => 'Sortie',
      'adjustment' => 'Ajustement',
      'transfer' => 'Transfert',
      'return' => 'Retour',
      _ => row['movement_type'] as String,
    };
    final quantity = (row['quantity'] as num?)?.toInt() ?? 0;
    final delta = row['movement_type'] == 'out' ? -quantity.abs() : quantity;
    final theme = Theme.of(context);
    final deltaColor = delta > 0
        ? (theme.brightness == Brightness.dark
            ? const Color(0xFF9DDBAF)
            : const Color(0xFF236B40))
        : delta < 0
            ? theme.colorScheme.error
            : theme.colorScheme.onSurfaceVariant;
    return ListTile(
      title: Text((row['products'] as Map?)?['name'] as String? ?? 'Produit'),
      subtitle: Text([
        type,
        (row['warehouse_locations'] as Map?)?['name'],
        if (date != null) DateFormat('dd/MM/yyyy HH:mm').format(date),
        row['notes'],
      ].whereType<String>().join(' · ')),
      trailing: Text(
        '${delta > 0 ? '+' : ''}${NumberFormat.decimalPattern('fr').format(delta)}',
        semanticsLabel: 'Variation du stock : $delta',
        style: theme.textTheme.labelLarge?.copyWith(color: deltaColor),
      ),
    );
  }
}
