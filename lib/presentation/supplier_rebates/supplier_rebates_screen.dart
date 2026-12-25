import '../../widgets/cash_count_grid.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/request_id.dart';
import '../../services/role_service.dart';
import '../../services/supplier_rebate_service.dart';
import '../../widgets/screen_state_view.dart';
import '../../widgets/treasury_account_picker.dart';

class SupplierRebatesScreen extends StatefulWidget {
  const SupplierRebatesScreen({super.key});

  @override
  State<SupplierRebatesScreen> createState() => _SupplierRebatesScreenState();
}

class _SupplierRebatesScreenState extends State<SupplierRebatesScreen> {
  final _service = SupplierRebateService();
  final _date = DateFormat('yyyy-MM-dd');
  final _amount = NumberFormat.decimalPatternDigits(
    locale: 'fr',
    decimalDigits: 2,
  );
  late DateTime _period;
  late Future<Map<String, dynamic>> _data;

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _period = DateTime(today.year, today.month);
    _data = _service.load(_date.format(_period));
  }

  void _refresh() =>
      setState(() => _data = _service.load(_date.format(_period)));

  void _changeMonth(int offset) {
    _period = DateTime(_period.year, _period.month + offset);
    _refresh();
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _editAgreement(
    Map<String, dynamic> supplier, {
    bool close = false,
  }) async {
    final form = GlobalKey<FormState>();
    String? start;
    String? end;
    double? rate;
    final title = close
        ? 'Clôturer l’accord'
        : supplier['eligible_from'] == null
            ? 'Créer un accord'
            : 'Modifier l’accord';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!close)
                  TextFormField(
                    decoration: const InputDecoration(labelText: 'Taux (%)'),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    validator: (value) {
                      rate = double.tryParse(
                        (value ?? '').trim().replaceAll(',', '.'),
                      );
                      if (rate == null ||
                          !rate!.isFinite ||
                          rate! <= 0 ||
                          rate! > 100) {
                        return 'Saisissez un taux supérieur à 0 et au plus égal à 100.';
                      }
                      return null;
                    },
                  ),
                TextFormField(
                  decoration: InputDecoration(
                    labelText: close
                        ? 'Premier jour hors accord'
                        : 'Date de prise d’effet',
                    hintText: 'AAAA-MM-JJ',
                  ),
                  keyboardType: TextInputType.datetime,
                  validator: (value) {
                    start = value?.trim();
                    return _validDate(start)
                        ? null
                        : 'Saisissez une date valide.';
                  },
                ),
                if (!close)
                  TextFormField(
                    decoration: const InputDecoration(
                      labelText: 'Premier jour hors accord (facultatif)',
                      hintText: 'AAAA-MM-JJ',
                    ),
                    keyboardType: TextInputType.datetime,
                    validator: (value) {
                      end = value?.trim();
                      if (end == null || end!.isEmpty) {
                        end = null;
                        return null;
                      }
                      if (!_validDate(end)) return 'Saisissez une date valide.';
                      if (_validDate(start) && end!.compareTo(start!) <= 0) {
                        return 'La date doit suivre la prise d’effet.';
                      }
                      return null;
                    },
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(dialogContext, true);
              }
            },
            child: Text(close ? 'Clôturer' : 'Enregistrer'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      await _service.saveAgreement(
        supplierId: supplier['id'] as String,
        start: start!,
        end: end,
        rate: rate,
        close: close,
      );
      if (mounted) _refresh();
    } on PostgrestException catch (error) {
      if (mounted) {
        _message(
          error.code == '22023'
              ? error.message
              : 'L’accord n’a pas pu être enregistré.',
        );
      }
    } catch (_) {
      if (mounted) _message('L’accord n’a pas pu être enregistré.');
    }
  }

  bool _validDate(String? value) {
    if (value == null) return false;
    final parsed = DateTime.tryParse(value);
    return parsed != null && _date.format(parsed) == value;
  }

  Future<void> _receive(Map<String, dynamic> row) async {
    final period = _date.format(_period);
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _ReceiptDialog(service: _service, row: row, period: period),
    );
    if (mounted && saved == true) _refresh();
  }

  Future<void> _openProof(String path) async {
    try {
      final url = await _service.proofUrl(path);
      if (!await launchUrl(
            Uri.parse(url),
            mode: LaunchMode.externalApplication,
          ) &&
          mounted) {
        _message('Le justificatif n’a pas pu être ouvert.');
      }
    } catch (_) {
      if (mounted) _message('Le justificatif n’a pas pu être ouvert.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Ristournes fournisseurs')),
      body: SafeArea(
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  onPressed: () => _changeMonth(-1),
                  icon: const Icon(Icons.chevron_left),
                  tooltip: 'Mois précédent',
                ),
                Expanded(
                  child: Text(
                    DateFormat.yMMMM('fr').format(_period),
                    style: text.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
                IconButton(
                  onPressed: () => _changeMonth(1),
                  icon: const Icon(Icons.chevron_right),
                  tooltip: 'Mois suivant',
                ),
              ],
            ),
            Expanded(
              child: FutureBuilder<Map<String, dynamic>>(
                future: _data,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (!snapshot.hasData) {
                    return ScreenStateView.error(
                      message: 'Les ristournes sont indisponibles.',
                      onAction: _refresh,
                    );
                  }
                  final data = snapshot.data!;
                  final suppliers = List<Map<String, dynamic>>.from(
                    data['suppliers'] as List? ?? const [],
                  );
                  final lines = List<Map<String, dynamic>>.from(
                    data['lines'] as List? ?? const [],
                  );
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(
                        'Taux de chaque accord appliqué aux marchandises facturées HT, hors livraison.',
                        style: text.bodyMedium,
                      ),
                      const Text(
                        'Les encaissements sont regroupés ici par mois d’accord. '
                        'Le tableau de bord les regroupe par date de réception.',
                      ),
                      if (((data['legacy_bill_count'] as num?) ?? 0) > 0)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Text(
                            'Certaines factures anciennes doivent être complétées avant d’être comptées.',
                          ),
                        ),
                      if (lines.isEmpty)
                        const ScreenStateView(
                          icon: Icons.receipt_long_outlined,
                          message: 'Aucune facture admissible pour ce mois.',
                        ),
                      for (final row in lines) _buildRebateCard(row),
                      if (RoleService.instance.hasPermission(
                            'finance.rebates.agreements',
                          ) &&
                          suppliers.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Text('Accords fournisseurs', style: text.titleLarge),
                        for (final supplier in suppliers)
                          Card(
                            margin: const EdgeInsets.only(top: 8),
                            child: ListTile(
                              title: Text(supplier['name'] as String),
                              subtitle: Text(
                                supplier['eligible_from'] == null
                                    ? 'Aucun accord'
                                    : "${supplier['rate_percent']} % depuis le ${supplier['eligible_from']}"
                                        "${supplier['eligible_until'] == null ? '' : ' · jusqu’au ${supplier['eligible_until']} exclu'}",
                              ),
                              trailing: supplier['eligible_from'] == null
                                  ? TextButton(
                                      onPressed: () => _editAgreement(supplier),
                                      child: const Text('Créer un accord'),
                                    )
                                  : PopupMenuButton<bool>(
                                      onSelected: (close) => _editAgreement(
                                        supplier,
                                        close: close,
                                      ),
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: false,
                                          child: Text('Modifier'),
                                        ),
                                        PopupMenuItem(
                                          value: true,
                                          child: Text('Clôturer'),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRebateCard(Map<String, dynamic> row) {
    final theme = Theme.of(context);
    final expected = row['expected'] as num;
    final received = row['received'] as num;
    final currency = row['currency'] as String;
    final status = expected <= 0
        ? 'Sans montant dû'
        : received >= expected
            ? 'Reçu'
            : received > 0
                ? 'Partiellement reçu'
                : 'Attendu';
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(row['name'] as String, style: theme.textTheme.titleMedium),
            Text('$status · ${row['invoice_count']} facture(s)'),
            const SizedBox(height: 8),
            Text(
              'Marchandises HT : ${_amount.format(row['net_basis'])} $currency',
            ),
            Text('Attendu : ${_amount.format(expected)} $currency'),
            Text('Encaissé : ${_amount.format(received)} $currency'),
            for (final receipt in row['receipts'] as List)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.attachment_outlined),
                title: Text('${_amount.format(receipt['amount'])} $currency'),
                subtitle: Text(
                  _date.format(
                    DateTime.parse(receipt['received_at']).toLocal(),
                  ),
                ),
                onTap: () => _openProof(receipt['proof_path'] as String),
              ),
            if (expected > received)
              OutlinedButton.icon(
                onPressed: () => _receive(row),
                icon: const Icon(Icons.payments_outlined),
                label: const Text('Enregistrer un encaissement'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ReceiptDialog extends StatefulWidget {
  const _ReceiptDialog({
    required this.service,
    required this.row,
    required this.period,
  });

  final SupplierRebateService service;
  final Map<String, dynamic> row;
  final String period;

  @override
  State<_ReceiptDialog> createState() => _ReceiptDialogState();
}

class _ReceiptDialogState extends State<_ReceiptDialog> {
  final _requestId = newRequestId();
  final _amount = TextEditingController();
  PlatformFile? _file;
  String? _proof;
  TreasuryAccount? _account;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: SupplierRebateService.proofTypes.keys.toList(),
        withData: true,
      );
      if (!mounted || result == null) return;
      final file = result.files.single;
      setState(() {
        _file = file;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Le justificatif n’a pas pu être sélectionné.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    final amount = _amount.text.trim().replaceAll(',', '.');
    final file = _file;
    if (!RegExp(r'^\d{1,16}(?:\.\d{1,2})?$').hasMatch(amount) ||
        (double.tryParse(amount) ?? 0) <= 0 ||
        file == null) {
      setState(
        () =>
            _error = 'Saisissez un montant positif et joignez un justificatif.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      _account ??= await pickTreasuryAccount(
        context,
        widget.row['currency'] as String,
        incoming: true,
        includeMobileMoney: true,
      );
      if (!mounted || _account == null) return;
      final cash = _account!.kind == 'cash';
      final notes = cash
          ? await confirmCashDenominations(context,
              currency: widget.row['currency'] as String,
              amount: num.parse(amount),
              title: 'Billetage de la ristourne reçue')
          : null;
      if (!mounted || (cash && notes == null)) return;
      _proof ??= await widget.service.uploadProof(file, _requestId);
      await widget.service.receive(
        requestId: _requestId,
        supplierId: widget.row['supplier_id'] as String,
        period: widget.period,
        currency: widget.row['currency'] as String,
        amount: amount,
        proofPath: _proof!,
        account: _account!,
        cashNotes: notes,
      );
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Encaissement non confirmé. Réessayez pour vérifier le même enregistrement.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    final proof = _proof;
    if (proof != null) {
      setState(() => _busy = true);
      try {
        await widget.service.discardUnusedProof(proof);
      } catch (_) {
        // A proof already posted to treasury is protected by the storage policy.
      }
    }
    if (mounted) Navigator.pop(context, proof != null);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_busy && _proof == null,
        child: AlertDialog(
          title: const Text('Encaisser une ristourne'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _amount,
                  enabled: !_busy && _proof == null,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: "Montant reçu (${widget.row['currency']})",
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busy || _proof != null ? null : _pick,
                  icon: const Icon(Icons.attach_file),
                  label: const Text('Joindre un justificatif'),
                ),
                if (_file case final file?)
                  Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                if (_error case final error?) Text(error),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _busy ? null : _cancel,
              child: const Text('Fermer'),
            ),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: const Text('Enregistrer'),
            ),
          ],
        ),
      );
}
