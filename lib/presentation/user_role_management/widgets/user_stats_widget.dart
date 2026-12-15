import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/responsive_card_grid.dart';
import 'user_role_visuals.dart';

class UserStatsWidget extends StatelessWidget {
  const UserStatsWidget({super.key, required this.statistics});

  final Map<String, dynamic> statistics;

  int _count(String key) => (statistics[key] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = _count('total_users');
    final active = _count('active_users');
    final roleCounts = {
      for (final role in userRoleVisuals.keys) role: _count('${role}_count'),
    };
    final percent =
        NumberFormat.decimalPercentPattern(locale: 'fr', decimalDigits: 1);
    String? mostCommon;
    var largestCount = 0;
    for (final entry in roleCounts.entries) {
      if (entry.value > largestCount) {
        mostCommon = userRoleLabel(entry.key);
        largestCount = entry.value;
      }
    }

    return ListView(
      padding: const EdgeInsets.all(AppTheme.spaceLarge),
      children: [
        ResponsiveCardGrid(
          maxColumns: 2,
          children: [
            _statCard(
                context, 'Total utilisateurs', total, Icons.people_outline),
            _statCard(
                context, 'Comptes actifs', active, Icons.check_circle_outline),
          ],
        ),
        const SizedBox(height: AppTheme.spaceSection),
        Text('Utilisateurs par rôle', style: theme.textTheme.titleLarge),
        const SizedBox(height: AppTheme.spaceMedium),
        for (final entry in roleCounts.entries)
          _roleCard(context, entry.key, entry.value, total, percent),
        const SizedBox(height: AppTheme.spaceMedium),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.spaceLarge),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Informations clés', style: theme.textTheme.titleMedium),
                const SizedBox(height: AppTheme.spaceSmall),
                _infoRow(context, 'Total des comptes', '$total'),
                const Divider(height: 1),
                _infoRow(context, 'Taux d’activité',
                    percent.format(total > 0 ? active / total : 0)),
                const Divider(height: 1),
                _infoRow(context, 'Rôle le plus fréquent', mostCommon ?? '—'),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _statCard(
      BuildContext context, String title, int value, IconData icon) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: theme.colorScheme.onSurfaceVariant, size: 19),
            const SizedBox(height: AppTheme.spaceSmall),
            Text('$value',
                style: theme.textTheme.headlineLarge?.copyWith(
                  fontSize: 32,
                  fontWeight: FontWeight.w700,
                )),
            Text(title, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  Widget _roleCard(BuildContext context, String role, int count, int total,
      NumberFormat percent) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fraction = total > 0 ? count / total : 0.0;
    return Card(
      margin: const EdgeInsets.only(bottom: AppTheme.spaceMedium),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spaceLarge),
        child: Column(
          children: [
            Row(
              children: [
                UserRoleIcon(role: role),
                const SizedBox(width: AppTheme.spaceMedium),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(userRoleLabel(role),
                          style: theme.textTheme.titleSmall),
                      Text(userCountLabel(count),
                          style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(width: AppTheme.spaceSmall),
                Text(percent.format(fraction),
                    style: theme.textTheme.labelMedium),
              ],
            ),
            const SizedBox(height: AppTheme.spaceMedium),
            LinearProgressIndicator(
              value: fraction.clamp(0.0, 1.0),
              color: colors.primary,
              backgroundColor: colors.surfaceContainerHighest,
              minHeight: 4,
              borderRadius: BorderRadius.circular(4),
              semanticsLabel: userRoleLabel(role),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(BuildContext context, String label, String value) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTheme.spaceMedium),
      child: Row(
        children: [
          Expanded(child: Text(label, style: text.bodyMedium)),
          const SizedBox(width: AppTheme.spaceMedium),
          Flexible(
              child: Text(value,
                  textAlign: TextAlign.end, style: text.titleSmall)),
        ],
      ),
    );
  }
}
