import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../services/role_service.dart';
import '../../../widgets/workspace_action_card.dart';

class B2bSupportInboxAction extends StatelessWidget {
  const B2bSupportInboxAction({super.key});

  @override
  Widget build(BuildContext context) {
    final roles = RoleService.instance;
    if (!roles.hasPermission('documents.admin') &&
        !roles.hasPermission('support.manage')) {
      return const SizedBox.shrink();
    }
    return WorkspaceActionCard(
      icon: const Icon(Icons.support_agent_outlined),
      label: 'Support B2B',
      accent: const Color(0xff4176ba),
      onPressed: () => Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const _B2bSupportInbox()),
      ),
    );
  }
}

class _B2bSupportInbox extends StatefulWidget {
  const _B2bSupportInbox();

  @override
  State<_B2bSupportInbox> createState() => _B2bSupportInboxState();
}

class _B2bSupportInboxState extends State<_B2bSupportInbox> {
  late Future<List<Map<String, dynamic>>> _requests = _load();

  Future<List<Map<String, dynamic>>> _load() async {
    return Supabase.instance.client
        .from('support_tickets')
        .select('id,subject,message,customers(company_name,phone,email)')
        .order('created_at', ascending: false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Demandes de support B2B')),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _requests,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: TextButton.icon(
                onPressed: () => setState(() => _requests = _load()),
                icon: const Icon(Icons.refresh),
                label: const Text('Chargement impossible · Réessayer'),
              ),
            );
          }
          final requests = snapshot.data;
          if (requests == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (requests.isEmpty) {
            return const Center(child: Text('Aucune demande de support.'));
          }
          return ListView.builder(
            itemCount: requests.length,
            itemBuilder: (context, index) {
              final request = requests[index];
              final customer = request['customers'] as Map?;
              return ExpansionTile(
                title: Text(request['subject'] as String),
                subtitle:
                    Text(customer?['company_name'] as String? ?? 'Client B2B'),
                children: [
                  ListTile(title: Text(request['message'] as String)),
                  for (final field in ['phone', 'email'])
                    if (customer?[field] case final String contact)
                      ListTile(title: SelectableText(contact)),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
