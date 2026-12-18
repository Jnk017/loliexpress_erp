import 'package:supabase_flutter/supabase_flutter.dart';

class AuthService {
  static AuthService? _instance;
  static AuthService get instance => _instance ??= AuthService._();
  AuthService._();

  SupabaseClient get _client => Supabase.instance.client;

  User? get currentUser => _client.auth.currentUser;
  bool get isAuthenticated => currentUser != null;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  Future<Set<String>> getEffectivePermissions() async {
    final result = await _client.rpc('get_my_permissions');
    return (result as List).cast<String>().toSet();
  }

  Future<AuthResponse> signIn(
      {required String email, required String password}) async {
    try {
      return await _client.auth
          .signInWithPassword(email: email, password: password);
    } catch (e) {
      throw Exception('Échec de connexion: ${e.toString()}');
    }
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
    String? fullName,
    String? role,
  }) async {
    try {
      final response = await _client.auth.signUp(
        email: email,
        password: password,
        data: {'full_name': fullName ?? ''},
      );
      return response;
    } catch (e) {
      throw Exception('Échec d\'inscription: ${e.toString()}');
    }
  }

  Future<void> signOut() async {
    try {
      await _client.auth.signOut();
    } catch (e) {
      throw Exception('Échec de déconnexion: ${e.toString()}');
    }
  }

  Future<void> resetPassword(String email) async {
    try {
      await _client.auth.signInWithOtp(
        email: email,
        shouldCreateUser: false,
      );
    } catch (e) {
      throw Exception('Échec de réinitialisation: ${e.toString()}');
    }
  }

  Future<void> verifyPasswordResetOtp({
    required String email,
    required String otp,
    required String password,
  }) async {
    try {
      await _client.auth.verifyOTP(
        email: email,
        token: otp,
        type: OtpType.email,
      );
      await _client.auth.updateUser(UserAttributes(password: password));
      await _client.auth.signOut();
    } catch (e) {
      throw Exception('Échec de validation OTP: ${e.toString()}');
    }
  }

  Future<bool> mustChangePassword() async {
    if (currentUser == null) return false;
    final profile = await getUserProfile();
    if (profile == null) {
      throw StateError('Profil utilisateur introuvable.');
    }
    if (profile['is_active'] != true) {
      await signOut();
      throw StateError('Ce compte utilisateur est désactivé.');
    }
    return profile['must_change_password'] == true;
  }

  Future<bool> requestEmailChange(String email) async {
    final result = await _client.auth.updateUser(UserAttributes(email: email));
    return result.user?.email?.toLowerCase() == email.toLowerCase();
  }

  Future<void> changePassword(String password) async {
    if (password.length < 8) {
      throw ArgumentError(
        'Le mot de passe doit contenir au moins 8 caractères.',
      );
    }
    await _client.auth.updateUser(UserAttributes(password: password));
    final user = currentUser;
    if (user != null) {
      final complete = await _client.rpc('complete_password_setup');
      if (complete != true) {
        throw StateError('Changement de mot de passe non confirmé.');
      }
    }
  }

  Future<String?> getUserRole() async {
    final user = currentUser;
    if (user == null) return null;
    try {
      final response = await _client
          .from('user_profiles')
          .select('role')
          .eq('id', user.id)
          .maybeSingle();
      return response?['role'] as String?;
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getUserProfile() async {
    final user = currentUser;
    if (user == null) return null;
    try {
      return await _client
          .from('user_profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();
    } catch (e) {
      return null;
    }
  }
}
