import 'package:intl/intl.dart';

/// Package factors are expressed directly in the product's base stock unit.
class StockPackaging {
  StockPackaging.fromProduct(Map? product)
      : baseUnit =
            (product?['unit_of_measure'] as String?)?.trim().isNotEmpty == true
                ? (product!['unit_of_measure'] as String).trim()
                : 'pièce' {
    final config = product?['inventory_packaging'];
    if (config is Map &&
        config['base_unit'] == baseUnit &&
        config['packages'] is Map) {
      for (final entry in (config['packages'] as Map).entries) {
        final label = entry.key;
        final factor = entry.value;
        if (label is String &&
            label.trim().isNotEmpty &&
            label.toLowerCase() != baseUnit.toLowerCase() &&
            factor is int &&
            factor >= 1) {
          _packages[label] = factor;
        }
      }
    }
  }

  final String baseUnit;
  final _packages = <String, int>{};
  static final _integer = NumberFormat.decimalPattern('fr');

  Map<String, int> get units => {
        ...Map.fromEntries(_packages.entries.toList()
          ..sort((a, b) {
            final byFactor = b.value.compareTo(a.value);
            return byFactor == 0 ? a.key.compareTo(b.key) : byFactor;
          })),
        baseUnit: 1,
      };

  int? toBase(int? quantity, String? unit) {
    final factor = units[unit];
    if (quantity == null ||
        factor == null ||
        quantity < 0 ||
        quantity > 2147483647 ~/ factor) {
      return null;
    }
    return quantity * factor;
  }

  String formatBase(int quantity) => _format(quantity, baseUnit);

  String format(int quantity) {
    if (quantity <= 0) return formatBase(quantity);
    var remainder = quantity;
    final parts = <String>[];
    for (final entry in units.entries) {
      if (entry.value == 1 && entry.key != baseUnit) continue;
      final count = remainder ~/ entry.value;
      if (count == 0) continue;
      parts.add(_format(count, entry.key));
      remainder %= entry.value;
    }
    return parts.join(' + ');
  }

  static String _format(int quantity, String unit) {
    const common = {
      'palette': 'palettes',
      'paquet': 'paquets',
      'pièce': 'pièces',
      'bouteille': 'bouteilles',
      'sac': 'sacs',
      'carton': 'cartons',
      'litre': 'litres',
      'mètre': 'mètres',
    };
    final label =
        quantity.abs() > 1 ? common[unit.toLowerCase()] ?? unit : unit;
    return '${_integer.format(quantity)} $label';
  }
}
