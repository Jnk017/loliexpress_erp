import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/request_id.dart';
import '../../services/personnel_service.dart';
import '../../theme/app_theme.dart';

class PersonnelPaymentDialog extends StatefulWidget {
  const PersonnelPaymentDialog({
    super.key,
    required this.service,
    required this.employee,
    required this.categories,
  });

  final PersonnelService service;
  final Map<String, dynamic> employee;
  final List<Map<String, dynamic>> categories;

  @override
  State<PersonnelPaymentDialog> createState() => _PersonnelPaymentDialogState();
}

class _PersonnelPaymentDialogState extends State<PersonnelPaymentDialog> {
  final _requestId = newRequestId();
  final _controller = TextEditingController();
  String _currency = 'CDF';
  String? _category;
  PlatformFile? _file;
  String? _proofPath;
  String? _error;
  bool _busy = false;

  bool get _editable => !_busy && _proofPath == null;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    try {
      final files = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: PersonnelService.proofTypes.keys.toList(),
        withData: true,
      );
      if (mounted && files != null) setState(() => _file = files.files.single);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Impossible de sélectionner le justificatif.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final amount = _controller.text.trim().replaceAll(',', '.');
    final category = _category;
    final file = _file;
    if (category == null ||
        file == null ||
        !RegExp(r'^\d{1,10}(?:\.\d{1,2})?$').hasMatch(amount) ||
        (double.tryParse(amount) ?? 0) <= 0) {
      setState(() => _error =
          'Indiquez une catégorie, un montant positif et un justificatif.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _proofPath ??= await widget.service.uploadProof(file, _requestId);
      await widget.service.submit(
        requestId: _requestId,
        employeeId: widget.employee['id'] as String,
        categoryId: category,
        currency: _currency,
        amount: amount,
        proofPath: _proofPath!,
      );
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Demande non confirmée. Réessayez pour vérifier le même enregistrement.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _close() async {
    final path = _proofPath;
    if (path != null) {
      setState(() => _busy = true);
      try {
        await widget.service.discardUnusedProof(path);
      } catch (_) {
        // The database protects a proof linked to a recorded request.
      }
    }
    if (mounted) Navigator.pop(context, path != null);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_busy && _proofPath == null,
        child: AlertDialog(
          title: const Text('Demande de paiement'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.employee['full_name'] as String),
                const SizedBox(height: AppTheme.spaceMedium),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Catégorie'),
                  items: [
                    for (final row in widget.categories)
                      DropdownMenuItem(
                          value: row['id'] as String,
                          child: Text(row['label'] as String)),
                  ],
                  onChanged: _editable ? (value) => _category = value : null,
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                DropdownButtonFormField<String>(
                  initialValue: _currency,
                  decoration: const InputDecoration(labelText: 'Devise'),
                  items: const [
                    DropdownMenuItem(value: 'CDF', child: Text('CDF')),
                    DropdownMenuItem(value: 'USD', child: Text('USD')),
                  ],
                  onChanged:
                      _editable ? (value) => _currency = value ?? 'CDF' : null,
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                TextField(
                  controller: _controller,
                  enabled: _editable,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Montant'),
                ),
                const SizedBox(height: AppTheme.spaceMedium),
                OutlinedButton.icon(
                  onPressed: _editable ? _pick : null,
                  icon: const Icon(Icons.attach_file),
                  label: const Text('Joindre un justificatif'),
                ),
                if (_file case final file?)
                  Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                if (_error case final error?)
                  Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: _busy ? null : _close, child: const Text('Fermer')),
            FilledButton(
                onPressed: _busy ? null : _save,
                child: const Text('Soumettre')),
          ],
        ),
      );
}
