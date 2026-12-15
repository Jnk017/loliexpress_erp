import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/mariel_settings_service.dart';

class MarielSettingsDialog extends StatefulWidget {
  const MarielSettingsDialog({super.key, this.service});

  final MarielSettingsService? service;

  @override
  State<MarielSettingsDialog> createState() => _MarielSettingsDialogState();
}

typedef _Model = ({String id, String name});

class _MarielSettingsDialogState extends State<MarielSettingsDialog> {
  static const _openRouter = 'OpenRouter';
  static const _providers = {
    'OpenAI': ('https://api.openai.com/v1', 'gpt-4o-mini'),
    'Gemini': (
      'https://generativelanguage.googleapis.com/v1beta/openai',
      'gemini-2.5-flash'
    ),
    _openRouter: ('https://openrouter.ai/api/v1', 'openai/gpt-4o-mini'),
  };
  static const List<_Model> _fallback = [
    (id: 'openai/gpt-4o-mini', name: 'OpenAI · GPT-4o mini'),
    (id: 'anthropic/claude-3-haiku', name: 'Anthropic · Claude 3 Haiku'),
    (id: 'google/gemini-2.0-flash', name: 'Google · Gemini 2.0 Flash'),
  ];

  final _key = TextEditingController();
  late final _service = widget.service ?? MarielSettingsService();
  String? _savedProvider;
  String? _savedModel;
  String _provider = _openRouter;
  String _modelId = _fallback.first.id;
  List<_Model> _models = _fallback;
  bool _hasSavedKey = false;
  bool _loading = true;
  bool _unavailable = false;
  bool _working = false;
  bool _verified = false;
  bool _usingFallback = true;
  String? _keyError;
  String? _notice;

  bool get _usesOpenRouter => _provider == _openRouter;
  bool get _canUseSavedKey => _hasSavedKey && _provider == _savedProvider;
  bool get _hasCredential => _key.text.trim().isNotEmpty || _canUseSavedKey;
  _Model get _model =>
      _models.where((model) => model.id == _modelId).firstOrNull ??
      (id: _modelId, name: _modelId);

  @override
  void initState() {
    super.initState();
    _loadConfiguration();
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _loadConfiguration() async {
    try {
      final response = await _service.load();
      if (!mounted) return;
      setState(() {
        _savedProvider = _providers.entries
            .where((entry) => entry.value.$1 == response['base_url'])
            .firstOrNull
            ?.key;
        _savedModel = response['model'] as String?;
        _hasSavedKey = response['has_key'] == true;
        _provider = _hasSavedKey ? _savedProvider ?? _openRouter : _openRouter;
        if (_provider == _savedProvider && _savedModel != null) {
          _modelId = _savedModel!;
        }
        _loading = false;
      });
      if (_usesOpenRouter && _canUseSavedKey) await _loadModels();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _unavailable = true;
      });
    }
  }

  void _changeProvider(String? provider) {
    if (provider == null || provider == _provider) return;
    setState(() {
      _key.clear();
      _provider = provider;
      _verified = false;
      _notice = null;
      _keyError = null;
      _usingFallback = true;
      _models = _fallback;
      _modelId = provider == _savedProvider && _savedModel != null
          ? _savedModel!
          : _providers[provider]!.$2;
    });
    if (_usesOpenRouter && _canUseSavedKey) _loadModels();
  }

  Future<void> _loadModels() async {
    setState(() {
      _working = true;
      _notice = null;
    });
    try {
      final result = await _service.openRouter('models', _key.text.trim());
      final models = [
        for (final row in result['models'] as List)
          (id: row['id'] as String, name: row['name'] as String),
      ];
      if (models.isEmpty) throw const FormatException();
      if (!mounted) return;
      setState(() {
        _models = models;
        _usingFallback = false;
        if (!models.any((model) => model.id == _modelId) &&
            !(_savedProvider == _openRouter && _savedModel == _modelId)) {
          _modelId = models.first.id;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _models = _fallback;
        _usingFallback = true;
        _notice = 'Catalogue indisponible. Modèles de secours affichés.';
        if (!_fallback.any((model) => model.id == _modelId) &&
            !(_savedProvider == _openRouter && _savedModel == _modelId)) {
          _modelId = _fallback.first.id;
        }
      });
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _testConnection() async {
    setState(() {
      _working = true;
      _verified = false;
      _keyError = null;
    });
    try {
      final result = await _service.openRouter('test', _key.text.trim());
      if (result['verified'] != true) throw const FormatException();
      if (mounted) setState(() => _verified = true);
    } on FunctionException catch (error) {
      if (!mounted) return;
      setState(() {
        _keyError = error.status == 400 || error.status == 422
            ? 'OpenRouter n’a pas accepté cette clé API.'
            : 'OpenRouter est indisponible. Réessayez dans un instant.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _keyError = 'Impossible de tester la connexion.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _pickModel() async {
    final models = [
      if (!_models.any((model) => model.id == _modelId)) _model,
      ..._models,
    ];
    final selected = await showDialog<_Model>(
      context: context,
      builder: (_) => _ModelPicker(
        models: models,
        selection: _modelId,
        usingFallback: _usingFallback,
      ),
    );
    if (mounted && selected != null) {
      setState(() => _modelId = selected.id);
    }
  }

  Future<void> _save() async {
    setState(() {
      _working = true;
      _keyError = null;
    });
    try {
      await _service.save(
          _providers[_provider]!.$1, _modelId, _key.text.trim());
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _keyError = 'La configuration n’a pas pu être enregistrée.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Configurer Mariel'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: _loading
              ? const LinearProgressIndicator()
              : _unavailable
                  ? const Text('Configuration indisponible.')
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DropdownButtonFormField<String>(
                          initialValue: _provider,
                          decoration:
                              const InputDecoration(labelText: 'Fournisseur'),
                          items: [
                            for (final provider in _providers.keys)
                              DropdownMenuItem(
                                  value: provider, child: Text(provider))
                          ],
                          onChanged: _working ? null : _changeProvider,
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _key,
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          enabled: !_working,
                          onChanged: (_) => setState(() {
                            _verified = false;
                            _keyError = null;
                          }),
                          decoration: InputDecoration(
                            labelText: 'Clé API',
                            helperText: _canUseSavedKey
                                ? 'Laissez vide pour conserver la clé enregistrée.'
                                : null,
                            helperMaxLines: 2,
                            errorText: _keyError,
                            errorMaxLines: 2,
                          ),
                        ),
                        if (_usesOpenRouter) ...[
                          const SizedBox(height: 16),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.expand_more),
                            onPressed: _working ? null : _pickModel,
                            label: Text('Modèle par défaut · ${_model.name}'),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              TextButton.icon(
                                icon: const Icon(Icons.refresh),
                                onPressed: _working || !_hasCredential
                                    ? null
                                    : _loadModels,
                                label: const Text('Actualiser'),
                              ),
                              TextButton.icon(
                                icon:
                                    Icon(_verified ? Icons.check : Icons.link),
                                onPressed: _working || !_hasCredential
                                    ? null
                                    : _testConnection,
                                label: Text(_verified
                                    ? 'Connexion vérifiée'
                                    : 'Tester la connexion'),
                              ),
                            ],
                          ),
                          if (_notice != null) Text(_notice!),
                        ],
                        if (_working) const LinearProgressIndicator(),
                      ],
                    ),
        ),
        actions: [
          TextButton(
              onPressed: _working ? null : () => Navigator.pop(context),
              child: const Text('Fermer')),
          FilledButton(
            onPressed: _loading ||
                    _unavailable ||
                    _working ||
                    !_hasCredential ||
                    (_usesOpenRouter && !_verified)
                ? null
                : _save,
            child: const Text('Enregistrer'),
          ),
        ],
      );
}

class _ModelPicker extends StatefulWidget {
  const _ModelPicker({
    required this.models,
    required this.selection,
    required this.usingFallback,
  });

  final List<_Model> models;
  final String selection;
  final bool usingFallback;

  @override
  State<_ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<_ModelPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final visible = widget.models
        .where((model) =>
            '${model.name} ${model.id}'.toLowerCase().contains(_query))
        .toList();
    return AlertDialog(
      title: const Text('Modèle OpenRouter'),
      content: SizedBox(
        width: 400,
        height: 310,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              decoration: const InputDecoration(
                labelText: 'Rechercher un modèle',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (value) =>
                  setState(() => _query = value.trim().toLowerCase()),
            ),
            const SizedBox(height: 8),
            Text(widget.usingFallback
                ? 'Modèles de secours'
                : 'Tarifs croissants'),
            Expanded(
              child: visible.isEmpty
                  ? const Center(child: Text('Aucun modèle correspondant.'))
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final model = visible[index];
                        return ListTile(
                          title: Text(model.name),
                          subtitle:
                              model.name == model.id ? null : Text(model.id),
                          trailing: model.id == widget.selection
                              ? const Icon(Icons.check)
                              : null,
                          selected: model.id == widget.selection,
                          onTap: () => Navigator.pop(context, model),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Fermer')),
      ],
    );
  }
}
