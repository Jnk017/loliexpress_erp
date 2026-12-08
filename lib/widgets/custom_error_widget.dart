import 'package:flutter/material.dart';

import '../routes/app_routes.dart';
import 'loliexpress_brand.dart';
import 'screen_state_view.dart';

class CustomErrorWidget extends StatelessWidget {
  const CustomErrorWidget({
    super.key,
    this.errorDetails,
    this.errorMessage,
  });

  final FlutterErrorDetails? errorDetails;
  final String? errorMessage;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ScreenStateView(
            icon: Icons.error_outline,
            illustration: Image.asset(
              LoliExpressBrand.emblemAsset,
              width: 68,
              height: 42,
              semanticLabel: 'LoliExpress',
            ),
            message:
                'Une erreur est survenue. Vous pouvez reprendre depuis votre tableau de bord.',
            actionLabel: 'Retour au tableau de bord',
            isError: true,
            onAction: () => returnToDashboard(context),
          ),
        ),
      );

  static void returnToDashboard(BuildContext context) {
    Navigator.maybeOf(context, rootNavigator: true)
        ?.pushNamedAndRemoveUntil(AppRoutes.initial, (_) => false);
  }
}
