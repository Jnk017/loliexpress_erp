import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/services/inventory_service.dart';

void main() {
  test(
      'sends the selected package to the transfer RPC and counts in base units',
      () async {
    final requests = <http.Request>[];
    final client = SupabaseClient(
      'https://example.test',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('"reference"', 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(client.dispose);
    final service = InventoryService(client: client);
    await service.transferStock(
      productId: 'product',
      sourceId: 'source',
      destinationId: 'destination',
      quantity: 2,
      unit: 'Paquet',
      reason: 'Réapprovisionnement',
    );
    await service.recordPhysicalCount(
      productId: 'product',
      warehouseId: 'source',
      expectedQuantity: 29,
      countedQuantity: 24,
      reason: 'Casse',
      responsibleId: 'keeper',
    );
    expect(requests[0].url.path, '/rest/v1/rpc/transfer_stock_packaged');
    expect(jsonDecode(requests[0].body), {
      'p_product_id': 'product',
      'p_source_id': 'source',
      'p_destination_id': 'destination',
      'p_quantity': 2,
      'p_unit': 'Paquet',
      'p_reason': 'Réapprovisionnement',
    });
    expect(requests[1].url.path, '/rest/v1/rpc/record_physical_stock_count');
    expect(jsonDecode(requests[1].body), {
      'p_product_id': 'product',
      'p_warehouse_id': 'source',
      'p_expected_quantity': 29,
      'p_counted_quantity': 24,
      'p_reason': 'Casse',
      'p_responsible': 'keeper',
    });
  });

  test('rejects unknown stock movement types before calling Supabase',
      () async {
    await expectLater(
      InventoryService().createStockMovement(
        productId: 'product',
        warehouseId: 'warehouse',
        quantity: 1,
        movementType: 'invalid',
      ),
      throwsArgumentError,
    );
  });
}
