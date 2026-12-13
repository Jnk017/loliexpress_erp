import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/presentation/settings_configuration/widgets/mariel_settings_dialog.dart';
import 'package:loliexpress_erp/theme/app_theme.dart';
import 'package:loliexpress_erp/services/mariel_settings_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  const models = [
    {'id': 'openai/gpt-4o-mini', 'name': 'OpenAI: GPT-4o mini'},
    {'id': 'google/gemini-2.5-flash', 'name': 'Google: Gemini 2.5 Flash'},
  ];

  Future<void> show(WidgetTester tester, MarielSettingsService service,
      {GlobalKey? capture}) async {
    tester.view.physicalSize = const Size(540, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(RepaintBoundary(
      key: capture,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        home: Scaffold(body: Builder(builder: (context) {
          return Center(
            child: FilledButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => MarielSettingsDialog(service: service),
              ),
              child: const Text('Ouvrir Mariel'),
            ),
          );
        })),
      ),
    ));
    await tester.tap(find.text('Ouvrir Mariel'));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'lists models, verifies the key and persists only the selected ID',
      (tester) async {
    final requests = <Map<String, dynamic>>[];
    await show(
        tester,
        _Settings((action, key) {
          requests.add({'action': action, if (key.isNotEmpty) 'api_key': key});
          return action == 'models' ? {'models': models} : {'verified': true};
        },
            onSave: (baseUrl, model, key) => requests.add({
                  'p_base_url': baseUrl,
                  'p_model': model,
                  'p_api_key': key,
                })));
    expect(requests, contains(equals({'action': 'models'})));
    expect(find.textContaining('https://'), findsNothing);
    final save = find.widgetWithText(FilledButton, 'Enregistrer');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.tap(find.textContaining('Modèle par défaut'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'gemini');
    await tester.pumpAndSettle();
    expect(find.text('OpenAI: GPT-4o mini'), findsNothing);
    await tester.tap(find.text('Google: Gemini 2.5 Flash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tester la connexion'));
    await tester.pumpAndSettle();
    expect(find.text('Connexion vérifiée'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'sk-or-test-candidate');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.tap(find.text('Tester la connexion'));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(
        requests,
        contains(equals({
          'action': 'test',
          'api_key': 'sk-or-test-candidate',
        })));
    expect(requests.last, {
      'p_base_url': 'https://openrouter.ai/api/v1',
      'p_model': 'google/gemini-2.5-flash',
      'p_api_key': 'sk-or-test-candidate',
    });
  });

  testWidgets('shows the fallback and blocks saving after a rejected key',
      (tester) async {
    await show(tester, _Settings((action, key) {
      throw FunctionException(status: action == 'models' ? 503 : 422);
    }));
    expect(find.textContaining('Modèles de secours affichés'), findsOneWidget);
    await tester.tap(find.text('Tester la connexion'));
    await tester.pumpAndSettle();
    expect(find.textContaining('n’a pas accepté'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Enregistrer'))
            .onPressed,
        isNull);
    await tester.tap(find.textContaining('Modèle par défaut'));
    await tester.pumpAndSettle();
    expect(find.text('Anthropic · Claude 3 Haiku'), findsOneWidget);
  });

  final capture = Platform.environment['MARIEL_CAPTURE'];
  if (capture != null) {
    testWidgets('capture the OpenRouter catalogue using the provider snapshot',
        (tester) async {
      final catalogue = jsonDecode(
          File(Platform.environment['MARIEL_CATALOGUE']!).readAsStringSync());
      await tester.runAsync(() async {
        await (FontLoader('Inter')
              ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf')))
            .load();
        final bytes =
            await File(Platform.environment['MARIEL_ICONS']!).readAsBytes();
        await (FontLoader('MaterialIcons')
              ..addFont(Future.value(ByteData.sublistView(bytes))))
            .load();
      });
      final boundaryKey = GlobalKey();
      await show(tester, _Settings((action, key) => {'models': catalogue}),
          capture: boundaryKey);
      Future<void> saveCapture(String path) async {
        final boundary = boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes =
              (await image.toByteData(format: ui.ImageByteFormat.png))!;
          File(path).writeAsBytesSync(bytes.buffer.asUint8List());
          image.dispose();
        });
      }

      await saveCapture(capture.replaceFirst('.png', '-parametres.png'));
      await tester.tap(find.textContaining('Modèle par défaut'));
      await tester.pumpAndSettle();
      expect(find.text('Tarifs croissants'), findsOneWidget);
      await saveCapture(capture);
    });
  }
}

class _Settings implements MarielSettingsService {
  _Settings(this.request, {this.onSave});

  final Map<String, dynamic> Function(String action, String key) request;
  final void Function(String url, String model, String key)? onSave;

  @override
  Future<Map<String, dynamic>> load() async => {
        'base_url': 'https://openrouter.ai/api/v1',
        'model': 'openai/gpt-4o-mini',
        'has_key': true,
      };

  @override
  Future<Map<String, dynamic>> openRouter(String action, String key) async =>
      request(action, key);

  @override
  Future<void> save(String baseUrl, String model, String key) async =>
      onSave?.call(baseUrl, model, key);
}
