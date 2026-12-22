import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/theme/app_theme.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/auth/login_page.dart';
import 'package:pre_ape/features/landing/landing_page.dart';
import 'package:pre_ape/features/legal/terms_gate.dart';
import 'package:pre_ape/features/surveys/survey_list_page.dart';

void main() {
  runApp(const ProviderScope(child: PreAPEApp()));
}

class PreAPEApp extends StatelessWidget {
  const PreAPEApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pre-APE',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: const AuthGate(),
    );
  }
}

/// Presentazione → login → elenco sopralluoghi; il wizard si apre sopra
/// l'elenco. Dopo un logout (o sessione scaduta) si torna al login.
class AuthGate extends ConsumerStatefulWidget {
  const AuthGate({super.key});

  @override
  ConsumerState<AuthGate> createState() => _AuthGateState();
}

enum _SignedOutView { landing, login, register }

class _AuthGateState extends ConsumerState<AuthGate> {
  _SignedOutView _view = _SignedOutView.landing;

  void _show(_SignedOutView view) {
    ref.read(authProvider).clearError();
    setState(() => _view = view);
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(authProvider).restore());
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(authProvider.select((a) => a.status));
    ref.listen(authProvider.select((a) => a.status), (prev, next) {
      if (prev == AuthStatus.signedIn && next == AuthStatus.signedOut) {
        setState(() => _view = _SignedOutView.login);
      }
    });
    switch (status) {
      case AuthStatus.restoring:
        return const Scaffold(
          body: Center(
            child: CircularProgressIndicator(color: AppColors.primary),
          ),
        );
      case AuthStatus.signedOut:
        return switch (_view) {
          _SignedOutView.landing => LandingPage(
              onLogin: () => _show(_SignedOutView.login),
              onRegister: () => _show(_SignedOutView.register),
            ),
          _ => LoginPage(
              // la chiave ricrea il modulo se si passa da accesso a registrazione
              key: ValueKey(_view),
              initialRegister: _view == _SignedOutView.register,
              onBack: () => _show(_SignedOutView.landing),
            ),
        };
      case AuthStatus.signedIn:
        return const TermsGate(child: SurveyListPage());
    }
  }
}
