import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:loliexpress_erp/services/order_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('submits packet quantity and unit without converting the payload twice',
      () async {
    final client = SupabaseClient('https://example.test', 'test-key',
        httpClient: MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/create_order_with_items');
      final payload = jsonDecode(request.body) as Map<String, dynamic>;
      expect(payload['p_items'], [
        {
          'product_id': 'water',
          'quantity': 2,
          'unit': 'Paquet',
          'base_units_per_sale_unit': 12,
          'unit_price': 375,
        },
      ]);
      return http.Response('{"id":"order-1","total_amount":9000}', 200,
          request: request, headers: {'content-type': 'application/json'});
    }));
    addTearDown(client.dispose);
    final order = await OrderService(client: client).createOrder(
      customerId: 'customer',
      items: const [
        {
          'product_id': 'water',
          'quantity': 2,
          'unit': 'Paquet',
          'base_units_per_sale_unit': 12,
          'unit_price': 375,
        },
      ],
    );
    expect(order['total_amount'], 9000);
  });
}
