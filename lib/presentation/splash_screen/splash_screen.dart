import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/auth_service.dart';
import '../../services/role_service.dart';
import '../../widgets/loliexpress_brand.dart';

/// Splash Screen for Loliexpress ERP
/// Provides branded app launch experience while initializing core ERP services
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;
  late Animation<double> _scaleAnimation;
  bool _isInitializing = true;

  @override
  void initState() {
    super.initState();
    _setupAnimations();
    _initializeApp();
  }

  void _setupAnimations() {
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 650),
      vsync: this,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: const Interval(0, 0.7, curve: Curves.easeOut),
      ),
    );

    _scaleAnimation = Tween<double>(begin: 0.94, end: 1).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: Curves.easeOutCubic,
      ),
    );

    _animationController.forward();
  }

  Future<void> _initializeApp() async {
    try {
      await Future<void>.delayed(const Duration(milliseconds: 750));
      if (!mounted) return;

      if (AuthService.instance.isAuthenticated) {
        if (await AuthService.instance.mustChangePassword()) {
          if (!mounted) return;
          Navigator.pushReplacementNamed(context, '/force-password-change');
          return;
        }
        await RoleService.instance.refreshRole();
        if (!mounted) return;

        Navigator.pushReplacementNamed(
            context, RoleService.instance.getHomeRoute());
      } else {
        Navigator.pushReplacementNamed(context, '/login-screen');
      }
    } catch (e) {
      if (!mounted) return;
      if (!AuthService.instance.isAuthenticated) {
        Navigator.pushReplacementNamed(context, '/login-screen');
        return;
      }
      if (mounted) {
        setState(() {
          _isInitializing = false;
        });

        await Future.delayed(const Duration(seconds: 5));
        if (mounted) {
          _showRetryDialog();
        }
      }
    }
  }

  void _showRetryDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        final theme = Theme.of(context);
        return AlertDialog(
          title: Text(
            'Erreur de connexion',
            style: theme.textTheme.titleLarge,
          ),
          content: Text(
            'Impossible de se connecter au serveur. Veuillez vérifier votre connexion Internet et réessayer.',
            style: theme.textTheme.bodyMedium,
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                setState(() {
                  _isInitializing = true;
                });
                _initializeApp();
              },
              child: Text(
                'Réessayer',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xff151419),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -0.18),
              radius: 0.82,
              colors: [Color(0xff38212c), Color(0xff19171f), Color(0xff151419)],
              stops: [0, 0.58, 1],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (reduceMotion)
                      const LoliExpressBrand(width: 228, onDark: true)
                    else
                      FadeTransition(
                        opacity: _fadeAnimation,
                        child: ScaleTransition(
                          scale: _scaleAnimation,
                          child:
                              const LoliExpressBrand(width: 228, onDark: true),
                        ),
                      ),
                    const SizedBox(height: 40),
                    if (_isInitializing && !reduceMotion) ...[
                      const SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          strokeCap: StrokeCap.round,
                          color: Color(0xffe6899e),
                          backgroundColor: Color(0xff543a45),
                        ),
                      ),
                      const SizedBox(height: 14),
                    ],
                    Text(
                      _isInitializing
                          ? 'Chargement…'
                          : 'Erreur d’initialisation',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: const Color(0xffd3c5cb),
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
