import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:loliexpress_erp/presentation/login_screen/login_screen.dart';
import 'package:loliexpress_erp/widgets/loliexpress_brand.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('forgot password opens OTP dialog', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));

    await tester.tap(find.text('Mot de passe oublié ?'));
    await tester.pumpAndSettle();

    expect(find.text('Réinitialisation par OTP'), findsOneWidget);
    expect(
      find.text('Entrez votre email pour recevoir un code OTP à 6 chiffres.'),
      findsOneWidget,
    );
    expect(find.text('Envoyer le code'), findsOneWidget);
  });

  testWidgets('compact login displays the brand and gives tap feedback',
      (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final haptics = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.pumpAndSettle();
    expect(find.byType(LoliExpressBrand), findsOneWidget);
    final submit = find.text('Se connecter');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();

    expect(haptics.single.arguments, 'HapticFeedbackType.lightImpact');
    expect(tester.takeException(), isNull);
  });
}
