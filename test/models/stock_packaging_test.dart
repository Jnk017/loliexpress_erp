import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/models/stock_packaging.dart';

void main() {
  final packaging = StockPackaging.fromProduct({
    'unit_of_measure': 'pièce',
    'inventory_packaging': {
      'base_unit': 'pièce',
      'packages': {'Paquet': 12, 'Palette': 1680},
    },
  });

  test('decomposes each warehouse stock from the largest package', () {
    final warehouses = {'ISPT KIN': 4000, 'UCCM': 120};
    expect(
        warehouses.map(
            (site, quantity) => MapEntry(site, packaging.format(quantity))),
        {
          'ISPT KIN': '2 palettes + 53 paquets + 4 pièces',
          'UCCM': '10 paquets',
        });
  });

  test('converts counts and preserves the signed physical difference', () {
    expect(packaging.toBase(2, 'Paquet'), 24);
    expect(
        packaging.formatBase(packaging.toBase(2, 'Paquet')! - 29), '-5 pièces');
    expect(packaging.toBase(0, 'Palette'), 0);
    expect(packaging.toBase(2147483647, 'Palette'), isNull);
    expect(packaging.toBase(1, 'sac'), isNull);
  });

  test('ignores package definitions for an incompatible base unit', () {
    final legacy = StockPackaging.fromProduct({
      'unit_of_measure': 'kg',
      'inventory_packaging': {
        'base_unit': 'g',
        'packages': {'Sac': 50000},
      },
    });
    expect(legacy.format(50), '50 kg');
    expect(legacy.units, {'kg': 1});
  });
}
