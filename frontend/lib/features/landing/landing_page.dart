/// Pagina di presentazione mostrata prima del login: cosa fa Pre-APE, per
/// chi è, come funziona, schermate reali (account demo, pratica di esempio).
///
/// "Prova gratis" porta alla registrazione solo quando privacy e termini
/// sono completi (`complete` di `GET /legal/{doc}`, cioè `LEGAL_*`
/// configurati); altrimenti mostra un messaggio con il contatto.
/// Le schermate stanno in `assets/images/landing/`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_spacing.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/legal/legal_page.dart';
import 'package:pre_ape/models/legal.dart';

// SEGNAPOSTO da sostituire prima della pubblicazione.
const kLandingContatto = '[CONTATTO DA INSERIRE]';
const kLandingPrezzo = '[PREZZO DA DEFINIRE]';

/// True quando informativa privacy e termini d'uso non hanno più segnaposto:
/// solo allora si apre la registrazione da "Prova gratis".
final registrationOpenProvider = FutureProvider<bool>((ref) async {
  final api = ref.watch(apiClientProvider);
  try {
    final docs = await Future.wait([
      api.getLegalDocument(LegalDoc.privacy),
      api.getLegalDocument(LegalDoc.termini),
    ]);
    return docs.every((d) => d.complete);
  } catch (_) {
    return false;
  }
});

class LandingPage extends ConsumerWidget {
  const LandingPage({super.key, required this.onLogin, required this.onRegister});

  final VoidCallback onLogin;
  final VoidCallback onRegister;

  static const _maxWidth = 1080.0;

  Future<void> _tryFree(BuildContext context, WidgetRef ref) async {
    final open = await ref.read(registrationOpenProvider.future);
    if (!context.mounted) return;
    if (open) {
      onRegister();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('landing_trial_dialog'),
        backgroundColor: AppColors.surface,
        title: const Text('Prove gratuite in apertura'),
        content: const Text(
          'Stiamo aprendo le prove gratuite a un primo gruppo di tecnici. '
          'Per provare Pre-APE scrivici: $kLandingContatto',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Chiudi'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 760;
    final pad = wide ? AppSpacing.xl : AppSpacing.md;

    Widget section(Widget child) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxWidth),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              child: child,
            ),
          ),
        );

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              section(_TopBar(onLogin: onLogin)),
              SizedBox(height: wide ? AppSpacing.xxl : AppSpacing.lg),
              section(_Hero(
                wide: wide,
                onTryFree: () => _tryFree(context, ref),
                onLogin: onLogin,
              )),
              const SizedBox(height: AppSpacing.lg),
              section(const _Disclaimer()),
              if (!wide) ...[
                const SizedBox(height: AppSpacing.xl),
                const Center(
                  child: _PhoneShot('passo3_classe',
                      width: 240,
                      label: 'Classe stimata e confronto con il riferimento'),
                ),
              ],
              SizedBox(height: wide ? AppSpacing.xxl : AppSpacing.xl),
              section(const _ForWhom()),
              SizedBox(height: wide ? AppSpacing.xxl : AppSpacing.xl),
              section(_Steps(wide: wide)),
              SizedBox(height: wide ? AppSpacing.xxl : AppSpacing.xl),
              section(_Screens(wide: wide)),
              SizedBox(height: wide ? AppSpacing.xxl : AppSpacing.xl),
              section(const _More()),
              SizedBox(height: wide ? AppSpacing.xxl : AppSpacing.xl),
              section(_Closing(
                onTryFree: () => _tryFree(context, ref),
                onLogin: onLogin,
              )),
              const SizedBox(height: AppSpacing.xl),
              section(const _Footer()),
              const SizedBox(height: AppSpacing.lg),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onLogin});

  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Row(
        children: [
          const Icon(Icons.energy_savings_leaf, color: AppColors.primary, size: 32),
          const SizedBox(width: AppSpacing.sm),
          const Text('Pre-APE', style: AppTextStyles.headlineMedium),
          const Spacer(),
          TextButton(
            key: const ValueKey('landing_login_top'),
            onPressed: onLogin,
            child: const Text('Accedi',
                style: TextStyle(
                    color: AppColors.primaryGlow, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.wide, required this.onTryFree, required this.onLogin});

  final bool wide;
  final VoidCallback onTryFree;
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Dal sopralluogo alla classe energetica stimata, '
          'con la scheda CENED già pronta',
          style: AppTextStyles.displayLarge.copyWith(fontSize: wide ? 40 : 30),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          'Raccogli i dati dell\'edificio dal telefono durante il sopralluogo. '
          'Pre-APE stima la classe energetica (da A4 a G), propone gli '
          'interventi che convengono e prepara la scheda di supporto per '
          'compilare CENED+2.0.',
          style: AppTextStyles.bodyLarge.copyWith(
              color: AppColors.textSecondary, height: 1.5),
        ),
        const SizedBox(height: AppSpacing.lg),
        _Ctas(onTryFree: onTryFree, onLogin: onLogin),
      ],
    );
    // Da telefono la schermata va sotto la nota APE (vedi LandingPage).
    if (!wide) return text;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(flex: 6, child: text),
        const SizedBox(width: AppSpacing.xxl),
        const Expanded(
          flex: 4,
          child: Center(
            child: _PhoneShot('passo3_classe',
                width: 280, label: 'Classe stimata e confronto con il riferimento'),
          ),
        ),
      ],
    );
  }
}

class _Ctas extends StatelessWidget {
  const _Ctas({required this.onTryFree, required this.onLogin, this.keySuffix = ''});

  final VoidCallback onTryFree;
  final VoidCallback onLogin;

  /// Distingue i pulsanti in fondo alla pagina da quelli in alto.
  final String keySuffix;

  @override
  Widget build(BuildContext context) {
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md));
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.sm,
      children: [
        SizedBox(
          height: 52,
          child: FilledButton(
            key: ValueKey('landing_try_free$keySuffix'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              shape: shape,
            ),
            onPressed: onTryFree,
            child: const Text('Prova gratis',
                style: TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white)),
          ),
        ),
        SizedBox(
          height: 52,
          child: OutlinedButton(
            key: ValueKey('landing_login$keySuffix'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.textPrimary,
              side: const BorderSide(color: AppColors.border),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              shape: shape,
            ),
            onPressed: onLogin,
            child: const Text('Accedi',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }
}

class _Disclaimer extends StatelessWidget {
  const _Disclaimer();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('landing_disclaimer'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.6)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, color: AppColors.warning),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                const TextSpan(
                  text: 'Stima preliminare, non sostituisce l\'APE. ',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const TextSpan(
                  text: 'Pre-APE aiuta a preparare il sopralluogo e a dare al '
                      'cliente una prima indicazione. L\'attestato di prestazione '
                      'energetica resta del certificatore, calcolato con il '
                      'software ufficiale.',
                ),
              ]),
              style: AppTextStyles.bodyMedium
                  .copyWith(color: AppColors.textPrimary, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppTextStyles.headlineLarge),
        if (subtitle != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(subtitle!,
              style: AppTextStyles.bodyMedium
                  .copyWith(color: AppColors.textSecondary, height: 1.45)),
        ],
        const SizedBox(height: AppSpacing.md),
      ],
    );
  }
}

class _ForWhom extends StatelessWidget {
  const _ForWhom();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle('Per chi è'),
        _Bullet(Icons.engineering_outlined,
            'Geometri, certificatori energetici e tecnici che fanno sopralluoghi '
            'su case e appartamenti.'),
        _Bullet(Icons.place_outlined,
            'Pensato per la Lombardia: la scheda di supporto segue i campi di '
            'CENED+2.0. I dati climatici coprono tutti i comuni italiani.'),
        _Bullet(Icons.phone_iphone_outlined,
            'Si usa dal browser, su telefono, tablet o computer: niente da '
            'installare.'),
      ],
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: AppColors.primary, size: 22),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(text,
                style: AppTextStyles.bodyLarge.copyWith(height: 1.45)),
          ),
        ],
      ),
    );
  }
}

class _Steps extends StatelessWidget {
  const _Steps({required this.wide});

  final bool wide;

  static const _items = [
    (
      '1',
      'Sopralluogo',
      'Indirizzo sulla mappa, zona climatica e gradi giorno del comune, poi '
          'edificio, pareti e serramenti, impianti e foto. Le scelte sono a '
          'pulsanti, pensate per il telefono.',
    ),
    (
      '2',
      'Stima',
      'Classe energetica da A4 a G rispetto all\'edificio di riferimento '
          '(DM 26/06/2015), con consumi, spesa annua ed emissioni stimati.',
    ),
    (
      '3',
      'Consegna',
      'Interventi migliorativi con costo, risparmio, incentivi e anni di '
          'rientro; report da scaricare (stampabile in PDF) e scheda CENED '
          'con i dati da ricopiare nel software.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final cards = [
      for (final (n, title, body) in _items)
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: AppColors.primary,
                child: Text(n,
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(title, style: AppTextStyles.titleLarge),
              const SizedBox(height: AppSpacing.xs),
              Text(body,
                  style: AppTextStyles.bodyMedium
                      .copyWith(color: AppColors.textSecondary, height: 1.45)),
            ],
          ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionTitle('Come funziona'),
        if (wide)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < cards.length; i++) ...[
                  if (i > 0) const SizedBox(width: AppSpacing.md),
                  Expanded(child: cards[i]),
                ],
              ],
            ),
          )
        else
          for (final c in cards) ...[c, const SizedBox(height: AppSpacing.sm)],
      ],
    );
  }
}

class _Screens extends StatelessWidget {
  const _Screens({required this.wide});

  final bool wide;

  static const _shots = [
    ('passo1_dati', 'Dati e clima del comune'),
    ('passo2_involucro', 'Involucro a pulsanti'),
    ('passo3_classe', 'Classe stimata'),
    ('interventi', 'Interventi e incentivi'),
  ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final perRow = wide ? 4 : 2;
      const gap = AppSpacing.md;
      final w = ((constraints.maxWidth - gap * (perRow - 1)) / perRow)
          .clamp(120.0, 240.0);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle('Le schermate',
              subtitle: 'Schermate vere dell\'app, su una pratica di esempio.'),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: gap,
            runSpacing: AppSpacing.lg,
            children: [
              for (final (file, label) in _shots)
                _PhoneShot(file, width: w, label: label),
            ],
          ),
        ],
      );
    });
  }
}

/// Schermata in una cornice da telefono, con didascalia.
class _PhoneShot extends StatelessWidget {
  const _PhoneShot(this.file, {required this.width, required this.label});

  final String file;
  final double width;
  final String label;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.xl),
              border: Border.all(color: AppColors.border, width: 3),
              boxShadow: AppShadows.glow,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.xl - 3),
              child: AspectRatio(
                aspectRatio: 585 / 1266,
                child: Image.asset(
                  'assets/images/landing/$file.jpg',
                  fit: BoxFit.cover,
                  semanticLabel: label,
                  errorBuilder: (_, __, ___) =>
                      const ColoredBox(color: AppColors.surface),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(label,
              textAlign: TextAlign.center,
              style:
                  AppTextStyles.bodySmall.copyWith(color: AppColors.textSecondary)),
        ],
      ),
    );
  }
}

class _More extends StatelessWidget {
  const _More();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle('Inoltre'),
        _Bullet(Icons.description_outlined,
            'Carichi la visura catastale in PDF e i dati catastali vengono letti '
            'in automatico (da verificare).'),
        _Bullet(Icons.architecture_outlined,
            'Dalla planimetria in scala ottieni muri, vani e aperture in un '
            'disegno CAD (DXF) da aprire nel tuo programma.'),
        _Bullet(Icons.cloud_done_outlined,
            'Le pratiche sono salvate sul server e le ritrovi da qualsiasi '
            'dispositivo; i documenti caricati sono cifrati.'),
      ],
    );
  }
}

class _Closing extends StatelessWidget {
  const _Closing({required this.onTryFree, required this.onLogin});

  final VoidCallback onTryFree;
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Prezzo e contatti', style: AppTextStyles.headlineMedium),
          const SizedBox(height: AppSpacing.sm),
          const _Placeholder('Prezzo: $kLandingPrezzo'),
          const SizedBox(height: AppSpacing.xs),
          const _Placeholder('Contatto: $kLandingContatto'),
          const SizedBox(height: AppSpacing.lg),
          _Ctas(onTryFree: onTryFree, onLogin: onLogin, keySuffix: '_end'),
        ],
      ),
    );
  }
}

/// Testo da completare: evidenziato perché non vada online così.
class _Placeholder extends StatelessWidget {
  const _Placeholder(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.6)),
      ),
      child: Text(text,
          style: AppTextStyles.bodyMedium.copyWith(color: AppColors.textPrimary)),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer();

  @override
  Widget build(BuildContext context) {
    const link = TextStyle(
      color: AppColors.primaryGlow,
      decoration: TextDecoration.underline,
      decorationColor: AppColors.primaryGlow,
    );
    return Column(
      children: [
        const Divider(color: AppColors.border),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.lg,
          runSpacing: AppSpacing.sm,
          children: [
            InkWell(
              key: const ValueKey('landing_privacy'),
              onTap: () => openLegalPage(context, LegalDoc.privacy),
              child: const Text('Informativa privacy', style: link),
            ),
            InkWell(
              key: const ValueKey('landing_termini'),
              onTap: () => openLegalPage(context, LegalDoc.termini),
              child: const Text("Termini d'uso", style: link),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text('Pre-APE · stima preliminare a supporto del sopralluogo',
            textAlign: TextAlign.center,
            style: AppTextStyles.bodySmall.copyWith(color: AppColors.textMuted)),
      ],
    );
  }
}
