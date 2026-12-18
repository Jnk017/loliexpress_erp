import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class OperationJournalAction extends StatelessWidget {
  const OperationJournalAction({super.key});

  @override
  Widget build(BuildContext context) {
    final SupabaseClient client;
    try {
      client = Supabase.instance.client;
    } catch (_) {
      return const SizedBox.shrink();
    }
    if (client.auth.currentSession == null) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Journal des opérations',
      icon: const Icon(Icons.history_outlined),
      onPressed: () => Navigator.of(context).pushNamed('/operation-journal'),
    );
  }
}
