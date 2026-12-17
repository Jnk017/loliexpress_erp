import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class HumanSupportButton extends StatefulWidget {
  const HumanSupportButton({super.key});

  @override
  State<HumanSupportButton> createState() => _HumanSupportButtonState();
}

class _HumanSupportButtonState extends State<HumanSupportButton> {
  bool _sending = false;

  Future<void> _handoff() async {
    var description = '';
    final value = await showDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: const Text('Parler à un humain'),
                  content: TextField(
                      maxLength: 2000,
                      maxLines: 4,
                      decoration: const InputDecoration(
                          labelText: 'Comment pouvons-nous vous aider ?',
                          counterText: ''),
                      onChanged: (text) =>
                          update(() => description = text.trim())),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Annuler')),
                    FilledButton(
                        onPressed: description.isEmpty
                            ? null
                            : () => Navigator.pop(context, description),
                        child: const Text('Envoyer la demande')),
                  ],
                )));
    if (value == null || !mounted) return;
    setState(() => _sending = true);
    var message = 'Votre demande a été transmise.';
    try {
      await Supabase.instance.client
          .rpc('submit_b2b_support_request', params: {'p_message': value});
    } catch (_) {
      message = 'Envoi impossible. Réessayez.';
    }
    if (!mounted) return;
    setState(() => _sending = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => OutlinedButton(
        onPressed: _sending ? null : _handoff,
        child: const Text('Parler à un humain'),
      );
}

class SupportTabWidget extends StatelessWidget {
  const SupportTabWidget({super.key});

  @override
  Widget build(BuildContext context) =>
      ListView(padding: const EdgeInsets.all(16), children: [
        Card(
            child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const ListTile(
                        leading: Icon(Icons.auto_awesome_outlined),
                        title: Text('Mariel'),
                        subtitle: Text(
                            'Posez une question sur les commandes et les factures de votre entreprise.')),
                    FilledButton(
                        onPressed: () =>
                            Navigator.of(context).pushNamed('/ai-assistant'),
                        child: const Text('Discuter avec Mariel')),
                    const HumanSupportButton(),
                  ],
                ))),
      ]);
}
