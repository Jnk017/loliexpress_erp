import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/treasury_account_picker.dart';

class SupplierRebateService {
  static const _bucket = 'supplier-rebate-proofs';
  static const proofTypes = {
    'pdf': 'application/pdf',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
  };

  SupabaseClient get _client => Supabase.instance.client;

  Future<Map<String, dynamic>> load(String month) async =>
      Map<String, dynamic>.from(
        await _client.rpc('get_supplier_rebates', params: {'p_period': month})
            as Map,
      );

  Future<void> saveAgreement({
    required String supplierId,
    required String start,
    String? end,
    double? rate,
    required bool close,
  }) async {
    await _client.rpc(
      'save_supplier_rebate_agreement',
      params: {
        'p_supplier_id': supplierId,
        'p_eligible_from': start,
        'p_eligible_until': end,
        'p_rate_percent': rate,
        'p_close': close,
      },
    );
  }

  Future<String> uploadProof(PlatformFile file, String requestId) async {
    final user = _client.auth.currentUser;
    if (user == null) throw StateError('Session absente');
    final extension = file.extension?.toLowerCase();
    final type = proofTypes[extension];
    final bytes = file.bytes;
    if (type == null ||
        bytes == null ||
        bytes.isEmpty ||
        bytes.length > 5 * 1024 * 1024) {
      throw const FormatException(
        'Choisissez un PDF ou une image de 5 Mo maximum.',
      );
    }
    final path = '${user.id}/$requestId.$extension';
    try {
      await _client.storage.from(_bucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: type),
          );
    } on StorageException catch (error) {
      // The same immutable request path can be retried after a lost response.
      if (error.statusCode != '409') rethrow;
    }
    return path;
  }

  Future<void> discardUnusedProof(String path) =>
      _client.storage.from(_bucket).remove([path]);

  Future<String> proofUrl(String path) =>
      _client.storage.from(_bucket).createSignedUrl(path, 60);

  Future<void> receive({
    required String requestId,
    required String supplierId,
    required String period,
    required String currency,
    required String amount,
    required String proofPath,
    required TreasuryAccount account,
    List<Map<String, num>>? cashNotes,
  }) async {
    await _client.rpc(
      cashNotes == null
          ? 'receive_supplier_rebate'
          : 'receive_supplier_rebate_with_notes',
      params: {
        'p_request_id': requestId,
        'p_supplier_id': supplierId,
        'p_period': period,
        'p_currency': currency,
        'p_amount': amount,
        'p_proof_path': proofPath,
        if (cashNotes == null) 'p_account_kind': account.kind,
        if (cashNotes != null) 'p_notes': cashNotes,
        'p_account_id': account.id,
      },
    );
  }
}
