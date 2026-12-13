import '../../../models/report_format.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/widgets.dart' as pdf;
import 'package:supabase_flutter/supabase_flutter.dart';

class DocumentsTabWidget extends StatefulWidget {
  const DocumentsTabWidget({super.key});

  @override
  State<DocumentsTabWidget> createState() => _DocumentsTabWidgetState();
}

class _DocumentsTabWidgetState extends State<DocumentsTabWidget> {
  static const _filters = {
    'all': 'Tout',
    'order': 'Bons de commande',
    'delivery': 'Bons de livraison',
    'invoice': 'Factures',
    'receipt': 'Reçus de paiement',
  };
  static const _types = {
    'order': 'Bon de commande',
    'delivery': 'Bon de livraison',
    'invoice': 'Facture',
    'receipt': 'Reçu de paiement',
  };

  final _client = Supabase.instance.client;
  late var _documents = _load();
  String _filter = 'all';
  String _search = '';
  String? _downloading;

  Future<List<Map<String, dynamic>>> _load() async {
    final rows = await _client.rpc('list_b2b_documents');
    final documents = List<Map<String, dynamic>>.from(rows as List);
    final ids = [
      for (final document in documents)
        if (const ['invoice', 'delivery'].contains(document['kind']))
          document['id'] as String,
    ];
    final attachments = <Map<String, dynamic>>[];
    for (var offset = 0; offset < ids.length; offset += 50) {
      attachments.addAll(await _client
          .from('document_attachments')
          .select('entity_type,entity_id,file_path,file_name')
          .inFilter('entity_id', ids.skip(offset).take(50).toList())
          .inFilter('entity_type', ['invoice', 'delivery']).order('uploaded_at',
              ascending: false));
    }
    final files = <(String, String), Map<String, dynamic>>{};
    for (final row in attachments) {
      files.putIfAbsent(
          (row['entity_type'] as String, row['entity_id'] as String),
          () => row);
    }
    return [
      for (final r in documents)
        {...r, ...?files[(r['kind'] as String, r['id'] as String)]},
    ];
  }

  Future<void> _download(Map<String, dynamic> row) async {
    final id = row['id'] as String;
    final kind = row['kind'] as String;
    setState(() => _downloading = id);
    try {
      final reference = row['reference'].toString();
      final safeReference =
          reference.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      Uint8List bytes;
      var filename = '$kind-$safeReference.pdf';
      if (row['file_path'] case final String path) {
        bytes = await _client.storage.from('erp-documents').download(path);
        filename = row['file_name'] as String? ?? filename;
      } else {
        final logo =
            await rootBundle.load('assets/images/loliexpress_emblem.png');
        final document = pdf.Document();
        final currency = row['currency'] as String? ?? 'CDF';
        final date = DateTime.tryParse(row['date'] as String? ?? '');
        final lines = row['lines'] as List? ?? [];
        final prices = kind != 'delivery';
        document.addPage(pdf.MultiPage(
            build: (_) => [
                  pdf.Image(pdf.MemoryImage(logo.buffer.asUint8List()),
                      width: 80, height: 44),
                  pdf.Header(level: 0, text: '${_types[kind]} - $reference'),
                  pdf.Text(row['customer_name'] as String? ?? ''),
                  if (date != null)
                    pdf.Text(DateFormat('dd/MM/yyyy').format(date.toLocal())),
                  pdf.SizedBox(height: 12),
                  if (lines.isNotEmpty)
                    pdf.TableHelper.fromTextArray(
                      headers: [
                        'Article',
                        'Qté',
                        if (prices) 'Prix unitaire',
                        if (prices) 'Montant'
                      ],
                      data: [
                        for (final line in lines)
                          [
                            line['label'],
                            line['quantity'],
                            if (prices) line['unit_price'],
                            if (prices) line['total'],
                          ],
                      ],
                    ),
                  if (row['amount'] case final num amount) ...[
                    if (row['subtotal'] case final num subtotal)
                      pdf.Text('Sous-total : $subtotal $currency'),
                    if (row['tax_amount'] case final num tax)
                      pdf.Text('TVA : $tax $currency'),
                    if (row['discount_amount'] case final num discount)
                      pdf.Text('Remise : $discount $currency'),
                    if (row['delivery_fee'] case final num delivery)
                      pdf.Text('Livraison : $delivery $currency'),
                    pdf.Header(
                        level: 1,
                        text:
                            '${kind == 'receipt' ? 'Montant reçu' : 'Total'} : ${ReportFormat.money(amount, currency)}'),
                  ],
                  if (row['terms'] case final String terms) pdf.Text(terms),
                ]));
        bytes = await document.save();
      }
      if (mounted) {
        await FilePicker.platform.saveFile(fileName: filename, bytes: bytes);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Téléchargement impossible. Réessayez.')));
      }
    } finally {
      if (mounted) setState(() => _downloading = null);
    }
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
              onChanged: (text) =>
                  setState(() => _search = text.trim().toLowerCase()),
              decoration: const InputDecoration(
                  labelText: 'Rechercher par référence',
                  prefixIcon: Icon(Icons.search))),
        ),
        SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final entry in _filters.entries)
                  Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                          label: Text(entry.value),
                          selected: _filter == entry.key,
                          onSelected: (_) =>
                              setState(() => _filter = entry.key))),
              ],
            )),
        Expanded(
            child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _documents,
          builder: (_, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                  child: OutlinedButton(
                      onPressed: () => setState(() => _documents = _load()),
                      child: const Text('Chargement impossible. Réessayer')));
            }
            final rows = snapshot.data!
                .where((row) =>
                    (_filter == 'all' || _filter == row['kind']) &&
                    row['reference'].toString().toLowerCase().contains(_search))
                .toList();
            if (rows.isEmpty) {
              return const Center(child: Text('Aucun document trouvé.'));
            }
            return ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: rows.length,
              itemBuilder: (_, index) {
                final row = rows[index];
                final date = DateTime.tryParse(row['date'] as String? ?? '');
                return Card(
                    child: ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: Text('${_types[row['kind']]} · ${row['reference']}'),
                  subtitle: date == null
                      ? null
                      : Text(DateFormat('dd/MM/yyyy').format(date.toLocal())),
                  trailing: _downloading == row['id']
                      ? const SizedBox.square(
                          dimension: 24,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : IconButton(
                          tooltip: 'Télécharger',
                          icon: const Icon(Icons.download_outlined),
                          onPressed: _downloading == null
                              ? () => _download(row)
                              : null),
                ));
              },
            );
          },
        )),
      ]);
}
