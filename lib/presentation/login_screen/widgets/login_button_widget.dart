import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class LoginButtonWidget extends StatelessWidget {
  const LoginButtonWidget({
    super.key,
    required this.onPressed,
    this.isLoading = false,
  });

  final VoidCallback onPressed;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const radius = BorderRadius.all(Radius.circular(16));
    const inkColor = Color(0xff951d3a);

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: isLoading
            ? null
            : const [
                BoxShadow(
                  color: Color(0x32951d3a),
                  blurRadius: 16,
                  offset: Offset(0, 6),
                ),
              ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xffb52b4a), inkColor],
            ),
          ),
          child: TextButton(
            onPressed: isLoading
                ? null
                : () {
                    HapticFeedback.lightImpact();
                    onPressed();
                  },
            style: ButtonStyle(
              enableFeedback: false,
              minimumSize: const WidgetStatePropertyAll(Size.fromHeight(56)),
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              ),
              shape: const WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: radius),
              ),
              overlayColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.pressed)
                    ? const Color(0x36000000)
                    : const Color(0x20ffffff),
              ),
            ),
            child: isLoading
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                      semanticsLabel: 'Connexion en cours',
                    ),
                  )
                : Text(
                    'Se connecter',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
