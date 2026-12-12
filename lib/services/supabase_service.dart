import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class SupabaseService {
  static SupabaseService? _instance;
  static SupabaseService get instance => _instance ??= SupabaseService._();

  SupabaseService._();

  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: '',
  );
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: '',
  );

  static const androidAuthCallback = 'com.loliexpress.erp://auth/callback';
  static const webAuthCallback = String.fromEnvironment('AUTH_REDIRECT_URL');
  static bool get usesAndroidCallback =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  // Initialize Supabase - call this in main()
  static Future<void> initialize() async {
    if (supabaseUrl.isEmpty || supabaseAnonKey.isEmpty) {
      throw Exception(
        'SUPABASE_URL and SUPABASE_ANON_KEY must be defined using --dart-define.',
      );
    }

    await Supabase.initialize(
      url: supabaseUrl,
      anonKey: supabaseAnonKey,
      authOptions: FlutterAuthClientOptions(
        authFlowType:
            usesAndroidCallback ? AuthFlowType.implicit : AuthFlowType.pkce,
        detectSessionInUri: !usesAndroidCallback,
      ),
      realtimeClientOptions: const RealtimeClientOptions(
        eventsPerSecond: 10,
      ),
    );
  }

  // Get Supabase client
  SupabaseClient get client => Supabase.instance.client;
}
