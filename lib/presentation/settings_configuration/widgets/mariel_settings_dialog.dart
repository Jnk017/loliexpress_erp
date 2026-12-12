import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class MarielSettingsDialog extends StatefulWidget {
  const MarielSettingsDialog({super.key});

  @override
  State<MarielSettingsDialog> createState() => _MarielSettingsDialogState();
}

class _MarielSettingsDialogState extends State<MarielSettingsDialog> {
  static const providers = {
    'OpenAI': ('https://api.openai.com/v1', 'gpt-4o-mini'),
    'Gemini': (
      'https://generativelanguage.googleapis.com/v1beta/openai',
      'gemini-2.5-flash'
    ),
    'OpenRouter': ('https://openrouter.ai/api/v1', 'openai/gpt-4o-mini'),
  };

  final _key = TextEditingController();
  late final _config =
      Supabase.instance.client.rpc('get_assistant_configuration');
  String? _provider;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _save(String provider) async {
    final (url, model) = providers[provider]!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Supabase.instance.client
          .rpc('save_assistant_configuration', params: {
        'p_base_url': url,
        'p_model': model,
        'p_api_key': _key.text.trim().isEmpty ? null : _key.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Vérifiez la clé et l’autorisation de configurer Mariel.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<dynamic>(
        future: _config,
        builder: (context, snapshot) {
          final current = snapshot.data;
          final matching = providers.entries.where(
              (e) => current is Map && current['base_url'] == e.value.$1);
          final provider = _provider ??
              (matching.isEmpty ? 'OpenRouter' : matching.first.key);
          final sameProvider =
              matching.isNotEmpty && matching.first.key == provider;
          final ready = snapshot.connectionState == ConnectionState.done &&
              !snapshot.hasError;
          return AlertDialog(
            title: const Text('Configurer Mariel'),
            scrollable: true,
            content: !ready
                ? (snapshot.hasError
                    ? const Text('Configuration indisponible.')
                    : const LinearProgressIndicator())
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    DropdownButtonFormField<String>(
                      initialValue: provider,
                      decoration:
                          const InputDecoration(labelText: 'Fournisseur'),
                      items: [
                        for (final name in providers.keys)
                          DropdownMenuItem(value: name, child: Text(name))
                      ],
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _provider = value),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                        controller: _key,
                        obscureText: true,
                        enabled: !_busy,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                            labelText: 'Clé API',
                            helperText: sameProvider
                                ? 'Laissez vide pour conserver la clé enregistrée.'
                                : null)),
                    if (_error case final error?) Text(error),
                  ]),
            actions: [
              TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: const Text('Fermer')),
              FilledButton(
                  onPressed: !ready ||
                          _busy ||
                          (!sameProvider && _key.text.trim().isEmpty)
                      ? null
                      : () => _save(provider),
                  child: const Text('Enregistrer')),
            ],
          );
        },
      );
}
