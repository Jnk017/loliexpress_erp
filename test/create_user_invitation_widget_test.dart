import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:loliexpress_erp/presentation/user_role_management/widgets/create_user_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sizer/sizer.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        detectSessionInUri: false,
      ),
    );
  });

  tearDownAll(() => Supabase.instance.dispose());

  testWidgets('admin user creation uses an invitation instead of a password', (
    tester,
  ) async {
    await tester.pumpWidget(
      Sizer(
        builder: (context, orientation, screenType) {
          return const MaterialApp(home: Scaffold(body: CreateUserDialog()));
        },
      ),
    );

    expect(find.textContaining('lien sécurisé d’invitation'), findsOneWidget);
    expect(find.text('Mot de passe temporaire'), findsNothing);
    final toggle = find.text('Utiliser un mot de passe temporaire');
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Mot de passe temporaire'), findsOneWidget);
    expect(find.textContaining('lien sécurisé d’invitation'), findsNothing);
  });
}
