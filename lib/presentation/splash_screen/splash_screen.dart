import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/auth_service.dart';
import '../../services/role_service.dart';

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
  late Animation<Offset> _slideAnimation;
  bool _isInitializing = true;
  String _initializationStatus = 'Initialisation...';

  @override
  void initState() {
    super.initState();
    _setupAnimations();
    _initializeApp();
  }

  void _setupAnimations() {
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 950),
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

    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.06),
      end: Offset.zero,
    ).animate(CurvedAnimation(
        parent: _animationController, curve: Curves.easeOutCubic));
    _animationController.forward();
  }

  Future<void> _initializeApp() async {
    try {
      await Future.delayed(const Duration(milliseconds: 800));
      if (mounted) {
        setState(() {
          _initializationStatus = 'Vérification de l\'authentification...';
        });
      }

      await Future.delayed(const Duration(milliseconds: 600));
      if (mounted) {
        setState(() {
          _initializationStatus = 'Chargement des préférences...';
        });
      }

      await Future.delayed(const Duration(milliseconds: 800));

      if (mounted) {
        setState(() {
          _isInitializing = false;
        });

        await Future.delayed(const Duration(milliseconds: 400));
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
      }
    } catch (e) {
      if (!AuthService.instance.isAuthenticated && mounted) {
        Navigator.pushReplacementNamed(context, '/login-screen');
        return;
      }
      if (mounted) {
        setState(() {
          _initializationStatus = 'Erreur d\'initialisation';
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
                  _initializationStatus = 'Initialisation...';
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
        backgroundColor: const Color(0xff191b1e),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final logoSize =
                  (constraints.maxWidth * 0.68).clamp(110.0, 290.0).toDouble();
              final artwork = Container(
                width: logoSize,
                height: logoSize,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x52cf1831),
                        blurRadius: 45,
                        spreadRadius: 3),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Image.asset(
                  'assets/images/loliexpress_brand_logo.png',
                  semanticLabel: 'LoliExpress — Grandir ensemble',
                  fit: BoxFit.contain,
                ),
              );
              return Stack(
                alignment: Alignment.center,
                children: [
                  const Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          colors: [Color(0xff362328), Color(0xff191b1e)],
                          radius: 0.85,
                        ),
                      ),
                    ),
                  ),
                  SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (reduceMotion)
                          artwork
                        else
                          FadeTransition(
                            opacity: _fadeAnimation,
                            child: SlideTransition(
                              position: _slideAnimation,
                              child: ScaleTransition(
                                  scale: _scaleAnimation, child: artwork),
                            ),
                          ),
                        const SizedBox(height: 36),
                        SizedBox(
                          width: 220,
                          child: Column(
                            children: [
                              if (_isInitializing && !reduceMotion)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: LinearProgressIndicator(
                                    minHeight: 3,
                                    color: const Color(0xffef3e4d),
                                    backgroundColor: const Color(0xff4a353b),
                                  ),
                                ),
                              const SizedBox(height: 14),
                              Text(
                                _initializationStatus,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium
                                    ?.copyWith(color: const Color(0xffefe9ea)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
