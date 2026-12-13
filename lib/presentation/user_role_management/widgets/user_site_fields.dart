import 'package:flutter/material.dart';

import '../../../services/user_management_service.dart';
import '../../../theme/app_theme.dart';

class UserSiteFields extends StatelessWidget {
  const UserSiteFields({
    super.key,
    required this.roles,
    required this.warehouses,
    required this.selected,
    required this.onChanged,
    required this.enabled,
  });

  final Set<String> roles;
  final List<Map<String, dynamic>> warehouses;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  final bool enabled;

  static List<String> selectionForSave(
      Set<String> roles, Set<String> selected) {
    return switch (userSiteScope(roles)) {
      UserSiteScope.global || UserSiteScope.none => [],
      UserSiteScope.single => selected.take(1).toList(),
      UserSiteScope.multiple => selected.toList(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final scope = userSiteScope(roles);
    if (scope == UserSiteScope.global) {
      return const ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.public),
        title: Text('Tous les sites (Global)'),
        subtitle:
            Text('Les permissions du rôle s’appliquent à tous les sites.'),
      );
    }
    if (scope == UserSiteScope.none) return const SizedBox.shrink();

    if (scope == UserSiteScope.single) {
      final value = selected.length == 1 ? selected.single : null;
      return DropdownButtonFormField<String>(
        key: ValueKey((scope, value)),
        initialValue: value,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Entrepôt de rattachement',
          prefixIcon: Icon(Icons.warehouse_outlined),
        ),
        items: [
          for (final warehouse in warehouses)
            DropdownMenuItem(
              value: warehouse['id'] as String,
              child: Text(warehouse['name'].toString(),
                  overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: enabled && warehouses.isNotEmpty
            ? (value) => onChanged({if (value != null) value})
            : null,
        validator: (value) =>
            value == null ? 'Sélectionnez un entrepôt actif.' : null,
      );
    }

    return FormField<Set<String>>(
      validator: (_) =>
          selected.isEmpty ? 'Sélectionnez au moins un entrepôt actif.' : null,
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Entrepôts de rattachement',
              style: Theme.of(context).textTheme.titleMedium),
          for (final warehouse in warehouses)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(warehouse['name'].toString()),
              value: selected.contains(warehouse['id']),
              activeColor: AppTheme.loliexpressRed,
              onChanged: enabled
                  ? (checked) {
                      final id = warehouse['id'] as String;
                      final values = {...selected};
                      if (checked == true) {
                        values.add(id);
                      } else {
                        values.remove(id);
                      }
                      field.didChange(values);
                      onChanged(values);
                    }
                  : null,
            ),
          if (field.errorText case final error?)
            Text(error,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ),
    );
  }
}
