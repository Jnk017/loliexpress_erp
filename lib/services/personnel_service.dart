import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class PersonnelService {
  static const _bucket = 'personnel-payment-proofs';
  static const proofTypes = {
    'pdf': 'application/pdf',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
  };

  SupabaseClient get _client => Supabase.instance.client;

  Future<List<Map<String, dynamic>>> employees() async =>
      await _client.from('personnel_employees').select().order('full_name');

  Future<List<Map<String, dynamic>>> categories() async => await _client
      .from('personnel_payment_categories')
      .select()
      .order('label');

  Future<void> createEmployee(String code, String name) async {
    await _client.rpc('create_personnel_employee', params: {
      'p_code': code,
      'p_name': name,
    });
  }

  Future<void> createCategory(String label) async {
    await _client
        .rpc('create_personnel_payment_category', params: {'p_label': label});
  }

  Future<void> setActive(String type, String id, bool active) async {
    await _client.rpc('set_personnel_reference_active', params: {
      'p_type': type,
      'p_id': id,
      'p_active': active,
    });
  }

  Future<List<Map<String, dynamic>>> history(
      String employeeId, int offset) async {
    final rows = await _client.rpc('personnel_payment_history', params: {
      'p_employee_id': employeeId,
      'p_offset': offset,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  Future<Map<String, dynamic>?> paymentDetails(String expenseId) => _client
      .from('personnel_payments')
      .select(
          'proof_path, personnel_employees(full_name,employee_code), personnel_payment_categories(label)')
      .eq('expense_id', expenseId)
      .maybeSingle();

  Future<String> uploadProof(PlatformFile file, String requestId) async {
    final user = _client.auth.currentUser;
    final ext = file.extension?.toLowerCase();
    final type = proofTypes[ext];
    final bytes = file.bytes;
    if (user == null) throw StateError('Session absente');
    if (type == null ||
        bytes == null ||
        bytes.isEmpty ||
        bytes.length > 5 * 1024 * 1024) {
      throw const FormatException(
          'Choisissez un PDF ou une image de 5 Mo maximum.');
    }
    final path = '${user.id}/$requestId.$ext';
    try {
      await _client.storage.from(_bucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: type),
          );
    } on StorageException catch (error) {
      if (error.statusCode != '409') rethrow;
    }
    return path;
  }

  Future<String> proofUrl(String path) =>
      _client.storage.from(_bucket).createSignedUrl(path, 60);

  Future<void> discardUnusedProof(String path) async {
    await _client.storage.from(_bucket).remove([path]);
  }

  Future<void> submit({
    required String requestId,
    required String employeeId,
    required String categoryId,
    required String currency,
    required String amount,
    required String proofPath,
  }) async {
    await _client.rpc('submit_personnel_payment', params: {
      'p_request_id': requestId,
      'p_employee_id': employeeId,
      'p_category_id': categoryId,
      'p_currency': currency,
      'p_amount': amount,
      'p_proof_path': proofPath,
    });
  }
}
