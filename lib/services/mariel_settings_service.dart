import 'package:supabase_flutter/supabase_flutter.dart';

class MarielSettingsService {
  MarielSettingsService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Future<Map<String, dynamic>> load() async {
    final result = await _client.rpc('get_assistant_configuration');
    return Map<String, dynamic>.from(result as Map);
  }

  Future<Map<String, dynamic>> openRouter(String action, String key) async {
    final result = await _client.functions.invoke('ai-assistant', body: {
      'action': action,
      if (key.isNotEmpty) 'api_key': key,
    });
    return Map<String, dynamic>.from(result.data as Map);
  }

  Future<void> save(String baseUrl, String model, String key) async {
    await _client.rpc('save_assistant_configuration', params: {
      'p_base_url': baseUrl,
      'p_model': model,
      'p_api_key': key.isEmpty ? null : key,
    });
  }
}
