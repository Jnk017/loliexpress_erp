import 'package:flutter/material.dart';
import 'package:sizer/sizer.dart';

import '../../services/ai_assistant_service.dart';
import '../../services/role_service.dart';
import '../customer_portal/widgets/support_tab_widget.dart';

class AiAssistantScreen extends StatefulWidget {
  const AiAssistantScreen({super.key});

  @override
  State<AiAssistantScreen> createState() => _AiAssistantScreenState();
}

class _AiAssistantScreenState extends State<AiAssistantScreen> {
  final _controller = TextEditingController();
  bool get _b2b {
    final roles = RoleService.instance;
    return roles.hasPermission('compat.b2b_customer') &&
        roles.hasPermission('customer.portal') &&
        !roles.hasPermission('finance.reports');
  }

  String get _welcome {
    if (_b2b) {
      return 'Bonjour. Posez une question sur les commandes et les factures de votre entreprise.';
    }
    final roles = RoleService.instance;
    if (roles.hasPermission('finance.reports') &&
        roles.hasPermission('finance.treasury') &&
        roles.hasPermission('stock.read')) {
      return 'Bonjour. Posez une question sur vos ventes, dépenses, créances, '
          'stock, caisse ou banques.';
    }
    if (roles.hasPermission('finance.reports')) {
      return 'Bonjour. Posez une question sur vos ventes, vos marges, vos charges, '
          'vos créances ou les prévisions disponibles.';
    }
    return 'Bonjour. Posez une question sur une activité accessible à votre profil.';
  }

  late final List<_ChatMessage> _messages = [
    _ChatMessage(role: 'assistant', text: _welcome),
  ];
  bool _isLoading = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final question = _controller.text.trim();
    if (question.isEmpty || _isLoading) return;
    setState(() {
      _messages.add(_ChatMessage(role: 'user', text: question));
      _controller.clear();
      _isLoading = true;
    });
    try {
      final answer = await AiAssistantService.instance.ask(question);
      if (!mounted) return;
      setState(() {
        _messages.add(_ChatMessage(role: 'assistant', text: answer));
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _messages.add(_ChatMessage(
          role: 'assistant',
          text:
              'Mariel est momentanément indisponible. Réessayez dans un instant.',
        ));
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Mariel')),
      body: Column(
        children: [
          Expanded(
            child: ListView.builder(
              padding: EdgeInsets.all(4.w),
              itemCount: _messages.length + (_isLoading ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= _messages.length) {
                  return const Align(
                    alignment: Alignment.centerLeft,
                    child: CircularProgressIndicator(),
                  );
                }
                final message = _messages[index];
                final isUser = message.role == 'user';
                return Align(
                  alignment:
                      isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    margin: EdgeInsets.only(bottom: 1.2.h),
                    padding: EdgeInsets.all(3.w),
                    constraints: BoxConstraints(maxWidth: 78.w),
                    decoration: BoxDecoration(
                      color: isUser
                          ? theme.colorScheme.primary
                          : theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      message.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: isUser
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (_b2b) const HumanSupportButton(),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.all(3.w),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        hintText: 'Posez votre question',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  SizedBox(width: 2.w),
                  IconButton.filled(
                    onPressed: _send,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatMessage {
  final String role;
  final String text;
  const _ChatMessage({required this.role, required this.text});
}
