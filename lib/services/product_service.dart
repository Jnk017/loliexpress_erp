import 'dart:math';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

class ProductService {
  static const _imageBucket = 'product-images';
  static const _imagePrefix = '$_imageBucket/';
  static const maxImageBytes = 5 * 1024 * 1024;
  static const imageContentTypes = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
  };
  static const _productSelection = '''
    id, sku, name, description, category_id, unit_price, image_url,
    barcode, is_active, created_at, updated_at, currency,
    unit_of_measure, min_stock_level, inventory_packaging, sale_packaged_prices, supplier_id,
    product_categories(name)
  ''';
  static ProductService? _instance;
  static ProductService get instance => _instance ??= ProductService._();
  ProductService._();

  SupabaseClient get _client => Supabase.instance.client;

  static Map<String, int>? stockByWarehouse(Map<String, dynamic> product) {
    final rows = product['inventory_stock'];
    if (rows is! List) return null;
    final totals = <String, int>{};
    for (final row in rows.whereType<Map>()) {
      if (row['warehouse_id'] case final String warehouse) {
        final quantity = (row['quantity'] as num?)?.toInt() ?? 0;
        totals.update(warehouse, (current) => current + quantity,
            ifAbsent: () => quantity);
      }
    }
    return totals;
  }

  Future<List<Map<String, dynamic>>> getProducts(
      {String? categoryId,
      String? search,
      int limit = 50,
      int offset = 0,
      bool includeStock = false,
      bool activeOnly = false}) async {
    try {
      final selection = includeStock
          ? '$_productSelection, inventory_stock(warehouse_id, quantity)'
          : _productSelection;
      var query = _client.from('products').select(selection);
      if (activeOnly) query = query.eq('is_active', true);
      if (categoryId != null) query = query.eq('category_id', categoryId);
      if (search != null && search.isNotEmpty) {
        query = query.or(
            'name.ilike.%$search%,sku.ilike.%$search%,barcode.ilike.%$search%');
      }
      final response = await query
          .order('name')
          .order('id')
          .range(offset, offset + limit - 1);
      return _withImageUrls([
        for (final row in response)
          if (includeStock)
            {
              ...row,
              'current_stock': stockByWarehouse(row)
                  ?.values
                  .fold<int>(0, (total, quantity) => total + quantity),
            }
          else
            row,
      ]);
    } catch (e) {
      throw Exception('Erreur lors du chargement des produits: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getB2bProducts({
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    final products = await getProducts(
      search: search,
      activeOnly: true,
      limit: limit,
      offset: offset,
    );
    if (products.isEmpty) return products;
    final rows = await _client.rpc('get_b2b_packaged_catalog_offers', params: {
      'p_product_ids': [for (final product in products) product['id']],
    }) as List;
    final offers = {for (final offer in rows) offer['product_id']: offer};
    if (offers.length != products.length) {
      throw StateError('Catalogue client indisponible.');
    }
    return [
      for (final product in products)
        {
          ...product,
          'unit_price': offers[product['id']]['unit_price'],
          'currency': offers[product['id']]['currency'],
          'negotiated': offers[product['id']]['negotiated'],
          'b2b_in_stock': offers[product['id']]['in_stock'],
          'packaged_prices': offers[product['id']]['packaged_prices'],
        },
    ];
  }

  Future<Map<String, dynamic>?> getProductById(String id) async {
    try {
      final product = await _client
          .from('products')
          .select(_productSelection)
          .eq('id', id)
          .maybeSingle();
      return product == null ? null : (await _withImageUrls([product])).single;
    } catch (e) {
      throw Exception('Erreur lors du chargement du produit: $e');
    }
  }

  Future<Map<String, dynamic>?> getProductByBarcode(String barcode) async {
    try {
      final product = await _client
          .from('products')
          .select(_productSelection)
          .eq('barcode', barcode)
          .maybeSingle();
      return product == null ? null : (await _withImageUrls([product])).single;
    } catch (e) {
      throw Exception('Produit non trouvé pour ce code-barres: $e');
    }
  }

  Future<Map<String, dynamic>> createProduct(
          Map<String, dynamic> productData) =>
      _client
          .from('products')
          .insert(productData)
          .select(_productSelection)
          .single();

  Future<Map<String, dynamic>> updateProduct(
    String id,
    Map<String, dynamic> productData,
  ) =>
      _client
          .from('products')
          .update(productData)
          .eq('id', id)
          .select(_productSelection)
          .single();

  Future<String> uploadProductImage(Uint8List bytes, String extension) async {
    final contentType = imageContentTypes[extension];
    final user = _client.auth.currentUser;
    if (user == null) throw StateError('Session expirée');
    if (contentType == null || bytes.isEmpty || bytes.length > maxImageBytes) {
      throw ArgumentError('Photo non valide');
    }
    final random = Random.secure();
    final token = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    final path = '${user.id}/$token.$extension';
    await _client.storage.from(_imageBucket).uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(contentType: contentType),
        );
    return '$_imagePrefix$path';
  }

  Future<void> discardUnusedProductImage(String reference) async {
    if (!reference.startsWith(_imagePrefix)) return;
    await _client.storage
        .from(_imageBucket)
        .remove([reference.substring(_imagePrefix.length)]);
  }

  Future<List<Map<String, dynamic>>> _withImageUrls(
    List<Map<String, dynamic>> products,
  ) async {
    final paths = <String>{
      for (final product in products)
        if (product['image_url'] case final String reference
            when reference.startsWith(_imagePrefix))
          reference.substring(_imagePrefix.length),
    };
    if (paths.isEmpty) return products;

    final urls = <String, String>{};
    try {
      final signedUrls = await _client.storage
          .from(_imageBucket)
          .createSignedUrls(paths.toList(), 3600);
      for (final signed in signedUrls) {
        if (signed.signedUrl.contains('?token=')) {
          urls['$_imagePrefix${signed.path}'] = signed.signedUrl;
        }
      }
    } on StorageException {
      // A missing photo must not prevent browsing the catalogue.
    }
    return [
      for (final product in products)
        {
          ...product,
          'image_url':
              (product['image_url'] as String? ?? '').startsWith(_imagePrefix)
                  ? urls[product['image_url']]
                  : product['image_url'],
        },
    ];
  }

  Future<void> deleteProduct(String id) async {
    try {
      await _client.from('products').delete().eq('id', id);
    } catch (e) {
      throw Exception('Erreur lors de la suppression du produit: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getCategories() async {
    try {
      final response =
          await _client.from('product_categories').select().order('name');
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      throw Exception('Erreur lors du chargement des catégories: $e');
    }
  }

  Future<Map<String, dynamic>> createCategory(String name,
      {String? description}) async {
    try {
      final response = await _client
          .from('product_categories')
          .insert({
            'name': name,
            if (description != null) 'description': description,
          })
          .select()
          .single();
      return response;
    } catch (e) {
      throw Exception('Erreur lors de la création de la catégorie: $e');
    }
  }

  Future<void> recordBarcodeScan(String barcode,
      {String? productId, String? scanType}) async {
    try {
      var resolvedProductId = productId;
      if (resolvedProductId == null) {
        final product = await getProductByBarcode(barcode);
        resolvedProductId = product?['id'] as String?;
      }
      if (resolvedProductId == null) return;

      await _client.from('barcode_scans').insert({
        'scanned_by': _client.auth.currentUser?.id,
        'product_id': resolvedProductId,
        'scan_type': scanType ?? 'lookup',
      });
    } catch (e) {
      // Non-critical, don't throw
    }
  }
}
