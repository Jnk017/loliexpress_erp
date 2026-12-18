import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/services/role_service.dart';

void main() {
  final roles = RoleService.instance;

  tearDown(() => roles.setRole(null));

  test('site reporting opens read-only management routes', () {
    roles.setRole('site_manager', permissions: {'reports.site'});
    expect(roles.canAccess('/reports-analytics'), isTrue);
    expect(roles.canAccess('/financial-dashboard'), isTrue);
    expect(roles.canAccess('/operation-journal'), isTrue);
    expect(roles.hasPermission('finance.treasury'), isFalse);
    expect(roles.canApproveExpenses, isFalse);
  });

  test('operational permissions do not open management reports', () {
    roles.setRole('cashier', permissions: {'sales.pos', 'stock.read'});
    expect(roles.canAccess('/reports-analytics'), isFalse);
    expect(roles.canAccess('/financial-dashboard'), isFalse);
    expect(roles.canAccess('/operation-journal'), isTrue);
  });
}
