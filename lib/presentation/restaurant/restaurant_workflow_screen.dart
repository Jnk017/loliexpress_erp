import '../../widgets/cash_count_grid.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/request_id.dart';
import '../../models/report_format.dart';
import '../../services/restaurant_print_service.dart';
import 'restaurant_invoice_list.dart';
import '../../widgets/screen_state_view.dart';
import '../../widgets/session_account_action.dart';

class RestaurantWorkflowScreen extends StatefulWidget {
  const RestaurantWorkflowScreen({super.key, required this.kitchen});

  final bool kitchen;

  @override
  State<RestaurantWorkflowScreen> createState() =>
      _RestaurantWorkflowScreenState();
}

class _RestaurantWorkflowScreenState extends State<RestaurantWorkflowScreen> {
  final _client = Supabase.instance.client;
  late Future<Map<String, dynamic>> _data = _load();
  bool _busy = false;
  final _printer = const RestaurantPrintService();

  Future<Map<String, dynamic>> _load() async => Map<String, dynamic>.from(
        await _client.rpc('get_restaurant_workflow',
            params: {'p_screen': widget.kitchen ? 'kds' : 'pos'}) as Map,
      );

  void _reload() => setState(() => _data = _load());

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) _reload();
    } catch (error) {
      if (mounted) {
        final code = error is PostgrestException ? error.code : null;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
          switch (code) {
            '42501' => 'Vous n’avez pas accès à ce ticket.',
            'P4302' => 'Le stock des intrants est insuffisant.',
            'P4303' => 'Le coût des intrants doit être rapproché.',
            'P4304' => 'Le statut du ticket a changé. Actualisez la liste.',
            _ =>
              'L’action n’a pas pu être confirmée. Actualisez avant de réessayer.',
          },
        )));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _newTicket(List<dynamic> recipes, List<dynamic> kitchens) async {
    final form = GlobalKey<FormState>();
    final requestId = newRequestId();
    String? recipe;
    String? kitchen;
    String table = '';
    int quantity = 1;

    DropdownButtonFormField<String> choice(
      String label,
      List<dynamic> rows,
      ValueChanged<String?> onChanged,
    ) =>
        DropdownButtonFormField<String>(
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          validator: (value) => value == null ? 'Sélection requise.' : null,
          items: [
            for (final row in rows)
              DropdownMenuItem(
                  value: row['id'] as String,
                  child: Text(row['name'] as String)),
          ],
          onChanged: onChanged,
        );

    final payload = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Nouveau ticket'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              choice('Plat', recipes, (value) => recipe = value),
              choice('Cuisine', kitchens, (value) => kitchen = value),
              TextFormField(
                maxLength: 40,
                decoration:
                    const InputDecoration(labelText: 'Table', counterText: ''),
                validator: (value) => value?.trim().isNotEmpty == true
                    ? null
                    : 'Indiquez la table.',
                onSaved: (value) => table = value!.trim(),
              ),
              TextFormField(
                initialValue: '1',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Nombre de plats'),
                validator: (value) {
                  final parsed = int.tryParse(value?.trim() ?? '');
                  return parsed != null && parsed > 0 && parsed <= 2147483647
                      ? null
                      : 'Saisissez une quantité positive.';
                },
                onSaved: (value) => quantity = int.parse(value!.trim()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Annuler')),
          FilledButton(
            onPressed: () {
              if (!form.currentState!.validate()) return;
              form.currentState!.save();
              Navigator.pop(dialog, {
                'p_request_id': requestId,
                'p_recipe_id': recipe,
                'p_warehouse_id': kitchen,
                'p_quantity': quantity,
                'p_table_label': table,
              });
            },
            child: const Text('Envoyer en cuisine'),
          ),
        ],
      ),
    );
    if (!mounted || payload == null) return;
    await _run(() async {
      await _client.rpc('send_restaurant_ticket', params: payload);
      if (!mounted) return;
      final dish =
          recipes.firstWhere((row) => row['id'] == payload['p_recipe_id']);
      try {
        await _printer.printKitchen(
          table: payload['p_table_label'] as String,
          dish: dish['name'] as String,
          quantity: payload['p_quantity'] as int,
        );
      } catch (_) {
        _printMessage(
            'Le ticket est en cuisine. L’impression du bon cuisine a échoué.');
      }
    });
  }

  Future<void> _collect(Map ticket) async {
    final id = ticket['id'] as String;
    await _run(() async {
      final accounts = await _client
          .rpc('restaurant_payment_accounts', params: {'p_id': id}) as List;
      if (!mounted) return;
      if (accounts.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Aucune caisse ou compte Mobile Money actif dans la devise du ticket sur ce site.'),
          showCloseIcon: true,
        ));
        return;
      }
      final total = ReportFormat.money(
          ticket['amount'] as num?, ticket['currency'] as String);
      final account = await showDialog<Map>(
        context: context,
        builder: (dialog) => SimpleDialog(
          title: Text('Encaisser $total'),
          children: [
            for (final account in accounts)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialog, account),
                child: Text(
                    "${account['name']} · ${account['kind'] == 'cash' ? 'Espèces' : 'Mobile Money'}"),
              ),
            TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Annuler')),
          ],
        ),
      );
      if (!mounted || account == null) return;
      final cash = account['kind'] == 'cash';
      final notes = cash
          ? await confirmCashDenominations(context,
              currency: ticket['currency'] as String,
              amount: ticket['amount'] as num,
              title: 'Billetage de l’encaissement Restaurant')
          : null;
      if (!mounted || (cash && notes == null)) return;
      final invoice = await _client.rpc(
          cash
              ? 'settle_restaurant_ticket_with_notes'
              : 'settle_restaurant_ticket',
          params: {
            'p_id': id,
            if (!cash) 'p_kind': account['kind'],
            if (cash) 'p_notes': notes,
            'p_account_id': account['id'],
          }) as Map;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text("Paiement enregistré · Facture ${invoice['invoice_number']}"),
        showCloseIcon: true,
      ));
      await _offerPrint(invoice['id'] as String);
    });
  }

  void _printMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), showCloseIcon: true),
    );
  }

  Future<void> _offerPrint(String invoiceId) async {
    try {
      final invoice = await _client.rpc(
        'get_restaurant_invoice_document',
        params: {'p_id': invoiceId},
      ) as Map?;
      if (!mounted) return;
      if (invoice == null) {
        _printMessage(
            'Paiement enregistré. La facture est indisponible pour l’impression.');
        return;
      }
      final email = invoice['email']?.toString().trim();
      final choice = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ListTile(
                    title: Text('Voulez-vous imprimer la facture ?')),
                ListTile(
                  leading: const Icon(Icons.receipt_outlined),
                  title: const Text('Ticket thermique 58 mm'),
                  subtitle: const Text('Recommandé pour le Restaurant'),
                  onTap: () => Navigator.pop(sheet, 'thermal'),
                ),
                ListTile(
                  leading: const Icon(Icons.print_outlined),
                  title: const Text('Facture A4'),
                  onTap: () => Navigator.pop(sheet, 'a4'),
                ),
                if (email != null && email.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.email_outlined),
                    title: const Text('Envoyer par e-mail'),
                    subtitle: Text(email),
                    onTap: () => Navigator.pop(sheet, 'email'),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(sheet),
                  child: const Text('Non merci'),
                ),
              ],
            ),
          ),
        ),
      );
      if (!mounted || choice == null) return;
      final bytes =
          await _printer.invoicePdf(invoice, thermal: choice == 'thermal');
      if (!mounted) return;
      final name = '${invoice['invoice_number']}.pdf';
      if (choice == 'email' && email != null) {
        await Printing.sharePdf(
            bytes: bytes,
            filename: name,
            subject: 'Facture ${invoice['invoice_number']}',
            emails: [email]);
      } else {
        await Printing.layoutPdf(
          name: name,
          format: choice == 'thermal'
              ? const PdfPageFormat(
                  RestaurantPrintService.thermalWidth, 150 * PdfPageFormat.mm)
              : PdfPageFormat.a4,
          onLayout: (_) => bytes,
        );
      }
    } catch (_) {
      _printMessage(
          'Paiement enregistré. L’impression ou le partage de la facture a échoué.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(
              widget.kitchen ? 'Préparation cuisine' : 'Service restaurant'),
          actions: [
            IconButton(
                tooltip: 'Actualiser',
                onPressed: _busy ? null : _reload,
                icon: const Icon(Icons.refresh)),
            IconButton(
                tooltip: 'Notifications',
                onPressed: () =>
                    Navigator.of(context).pushNamed('/notifications-center'),
                icon: const Icon(Icons.notifications_outlined)),
            if (!widget.kitchen)
              IconButton(
                tooltip: 'Factures restaurant',
                onPressed: () => showRestaurantInvoices(context),
                icon: const Icon(Icons.receipt_long_outlined),
              ),
            const SessionAccountAction(),
          ],
        ),
        body: SafeArea(
          child: FutureBuilder<Map<String, dynamic>>(
            future: _data,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (!snapshot.hasData) {
                return ScreenStateView.error(
                    message: 'Impossible de charger les tickets.',
                    onAction: _reload);
              }
              final data = snapshot.data!;
              final recipes = data['recipes'] as List? ?? [];
              final kitchens = data['kitchens'] as List? ?? [];
              final tickets = data['tickets'] as List? ?? [];
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (!widget.kitchen)
                    FilledButton.icon(
                      onPressed: _busy || recipes.isEmpty || kitchens.isEmpty
                          ? null
                          : () => _newTicket(recipes, kitchens),
                      icon: const Icon(Icons.add),
                      label: const Text('Nouveau ticket'),
                    ),
                  if (!widget.kitchen && (recipes.isEmpty || kitchens.isEmpty))
                    const ListTile(
                        title: Text(
                            'Une cuisine active sur votre site et une recette sont nécessaires.')),
                  if (tickets.isEmpty)
                    ListTile(
                        leading: const Icon(Icons.receipt_long_outlined),
                        title: const Text('Aucun ticket en cours.'),
                        subtitle: widget.kitchen
                            ? const Text(
                                'Les tickets envoyés en cuisine apparaîtront ici. Une cuisine active est requise.')
                            : null),
                  for (final ticket in tickets) _ticket(ticket as Map),
                ],
              );
            },
          ),
        ),
      );

  Widget _ticket(Map ticket) {
    final status = ticket['status'];
    final label = switch (status) {
      'ordered' => 'En attente',
      'preparing' => 'En préparation',
      'prepared' => 'Prêt',
      'served' => 'Servi · À encaisser',
      _ => 'En cours',
    };
    final action = switch ((widget.kitchen, status)) {
      (true, 'ordered') => ('prepare', 'Commencer la préparation'),
      (true, 'preparing') => ('ready', 'Marquer prêt'),
      (false, 'ordered') => ('cancel', 'Annuler le ticket'),
      (false, 'prepared') => ('serve', 'Marquer servi'),
      _ => null,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Table ${ticket['table_label'] ?? '—'}',
                style: Theme.of(context).textTheme.headlineSmall),
            Text("${ticket['quantity']} × ${ticket['dish']} · $label"),
            Text(ticket['kitchen'] as String),
            if (!widget.kitchen && status == 'served')
              FilledButton.icon(
                onPressed: _busy ? null : () => _collect(ticket),
                icon: const Icon(Icons.point_of_sale_outlined),
                label: const Text('Encaisser'),
              ),
            if (action != null) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _run(() async => _client.rpc(
                          'transition_restaurant_ticket',
                          params: {'p_id': ticket['id'], 'p_action': action.$1},
                        )),
                child: Text(action.$2),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
