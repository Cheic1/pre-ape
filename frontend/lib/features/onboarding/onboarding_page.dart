import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/core/constants/app_spacing.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/draft_store.dart';
import 'package:pre_ape/features/onboarding/survey_autosave.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/features/widgets/energy_gauge.dart';
import 'package:pre_ape/features/onboarding/step1_general_data.dart';
import 'package:pre_ape/features/onboarding/step2_building.dart';
import 'package:pre_ape/features/onboarding/step3_envelope.dart';
import 'package:pre_ape/features/onboarding/step4_systems.dart';
import 'package:pre_ape/features/onboarding/step5_photos.dart';
import 'package:pre_ape/features/onboarding/step6_results.dart';
import 'package:pre_ape/features/onboarding/survey_save.dart';

class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage>
    with WidgetsBindingObserver {
  /// null in modalità amministratore o senza sessione: si salva solo a mano.
  SurveyAutosave? _autosave;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final user = ref.read(authProvider).user;
    if (user != null && editsOwnSurvey(ref)) {
      _autosave = SurveyAutosave(
        survey: ref.read(surveyProvider),
        api: ref.read(apiClientProvider),
        store: ref.read(draftStoreProvider),
        userId: user.id,
        onConflict: _onConflict,
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autosave?.dispose();
    super.dispose();
  }

  /// Pagina in secondo piano o in chiusura (telefono bloccato, altra app).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    _autosave?.writeDraft();
    if (state != AppLifecycleState.inactive) _autosave?.saveNow();
  }

  Future<void> _onConflict() async {
    if (!mounted) return;
    final choice = await resolveConflict(context, ref);
    if (choice != null) _autosave?.resume();
  }

  /// "Salva" a mano, anche dopo un conflitto lasciato in sospeso.
  Future<bool> _save() async {
    final saved = await saveSurvey(context, ref);
    if (saved) _autosave?.resume();
    return saved;
  }

  @override
  Widget build(BuildContext context) {
    final notifier = ref.watch(surveyProvider);
    final survey = notifier.data;
    final currentStep = notifier.currentStep;

    return PopScope(
      canPop: !notifier.dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit(context, ref);
      },
      child: Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(context, ref, survey, currentStep),
            _buildStepIndicator(ref, currentStep),
            Expanded(
              // Un'altra versione caricata = campi di testo da ricreare.
              child: KeyedSubtree(
                key: ValueKey('session_${notifier.session}'),
                child: _buildStepContent(context, ref, currentStep),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  /// Leave the wizard: unsaved changes are saved as a draft first; if the
  /// save fails the user decides whether to discard them.
  Future<void> _exit(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(surveyProvider);
    final navigator = Navigator.of(context);
    if (!notifier.dirty) {
      navigator.pop();
      return;
    }
    if (await _save()) {
      navigator.pop();
      return;
    }
    // Sessione scaduta (wizard già chiuso) o altra versione appena aperta.
    if (!context.mounted || !navigator.canPop() || !notifier.dirty) return;
    final kept = await _autosave?.writeDraft();
    if (!context.mounted) return;
    final leave = await showDialog<_Leave>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Uscire senza salvare?'),
        content: Text(switch (kept) {
          true => 'Il salvataggio sul server non è riuscito. Le modifiche '
              'restano su questo dispositivo: le ritrovi nell\'elenco dei '
              'sopralluoghi.',
          false => 'Il salvataggio sul server non è riuscito. I dati restano su '
              'questo dispositivo, ma le ultime foto non ci stanno: uscendo '
              'si perdono.',
          null => 'Il salvataggio non è riuscito: le modifiche andranno perse.',
        }),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Resta'),
          ),
          TextButton(
            key: const ValueKey('exit_discard'),
            onPressed: () => Navigator.of(ctx).pop(_Leave.discard),
            child: Text(kept == null ? 'Esci' : 'Elimina le modifiche',
                style: const TextStyle(color: AppColors.error)),
          ),
          if (kept != null)
            FilledButton(
              key: const ValueKey('exit_keep'),
              onPressed: () => Navigator.of(ctx).pop(_Leave.keep),
              child: const Text('Esci e tieni la bozza'),
            ),
        ],
      ),
    );
    if (leave == null) return;
    if (leave == _Leave.keep) _autosave?.stop(); // la bozza locale resta
    notifier.startNew(); // drop the unsaved state
    navigator.pop();
  }

  Widget _buildHeader(
      BuildContext context, WidgetRef ref, SurveyData survey, int currentStep) {
    final saving = ref.watch(surveyProvider.select((n) => n.saving));
    final title = (survey.title?.trim().isNotEmpty ?? false)
        ? survey.title!.trim()
        : (survey.surveyId == null ? 'Nuovo sopralluogo' : 'Sopralluogo');
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => ref.read(surveyProvider.notifier).goToStep(SurveyNotifier.totalSteps),
            child: EnergyGauge(score: survey.score, size: 72),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    survey.status == 'completed' ? 'Completato' : 'Bozza',
                    if (survey.result?.hasClass == false)
                      'mancano dati per la classe'
                    else if (survey.result != null)
                      'EP ${survey.result!.epGlNren.toStringAsFixed(0)} kWh/m²a',
                    if (survey.estimating) 'calcolo…',
                  ].join(' · '),
                  style: AppTextStyles.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_autosave case final autosave?)
                  ListenableBuilder(
                    listenable: autosave,
                    builder: (_, __) => Text(
                      autosave.status.label,
                      key: const ValueKey('autosave_status'),
                      style: AppTextStyles.bodySmall.copyWith(
                        color: switch (autosave.status) {
                          AutosaveStatus.offline ||
                          AutosaveStatus.expired ||
                          AutosaveStatus.failed ||
                          AutosaveStatus.conflict =>
                            AppColors.warning,
                          _ => null,
                        },
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('wizard_save'),
            tooltip: 'Salva bozza',
            onPressed: saving ? null : _save,
            icon: saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: AppColors.primary),
                  )
                : const Icon(Icons.save_outlined, color: AppColors.textMuted),
          ),
          IconButton(
            key: const ValueKey('wizard_close'),
            tooltip: 'Salva ed esci',
            onPressed: saving ? null : () => _exit(context, ref),
            icon: const Icon(Icons.close, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }

  static const _stepLabels = ['Dati', 'Edificio', 'Involucro', 'Impianti', 'Foto', 'Risultati'];

  Widget _buildStepIndicator(WidgetRef ref, int currentStep) {
    final notifier = ref.read(surveyProvider.notifier);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: LayoutBuilder(builder: (context, constraints) {
        // On phones only the current step keeps its label.
        final wide = constraints.maxWidth >= 520;
        return Row(
          children: [
            for (var i = 1; i <= _stepLabels.length; i++) ...[
              if (i > 1) Expanded(child: _StepLine(isActive: currentStep >= i)),
              InkWell(
                key: ValueKey('step_dot_$i'),
                borderRadius: BorderRadius.circular(20),
                onTap: () => notifier.goToStep(i),
                child: _StepDot(
                  step: i,
                  label: wide || currentStep == i ? _stepLabels[i - 1] : '',
                  isActive: currentStep == i,
                  isCompleted: currentStep > i,
                ),
              ),
            ],
          ],
        );
      }),
    );
  }

  Widget _buildStepContent(BuildContext context, WidgetRef ref, int currentStep) {
    return switch (currentStep) {
      2 => const Step2Building(),
      3 => const Step3Envelope(),
      4 => const Step4Systems(),
      5 => const Step5Photos(),
      6 => const Step6Results(),
      _ => const Step1GeneralData(),
    };
  }
}

enum _Leave { keep, discard }

class _StepDot extends StatelessWidget {
  final int step;
  final String label;
  final bool isActive;
  final bool isCompleted;

  const _StepDot({
    required this.step,
    required this.label,
    required this.isActive,
    required this.isCompleted,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isActive ? AppColors.primary : AppColors.surfaceElevated,
            border: Border.all(
              color: isActive ? AppColors.primary : AppColors.border,
              width: 1.5,
            ),
          ),
          child: isCompleted
              ? const Icon(Icons.check, color: Colors.white, size: 16)
              : Center(
                  child: Text(
                    step.toString(),
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: (isActive
                  ? AppTextStyles.labelMedium.copyWith(color: AppColors.primary)
                  : AppTextStyles.labelMedium)
              .copyWith(fontSize: 10),
        ),
      ],
    );
  }
}

class _StepLine extends StatelessWidget {
  final bool isActive;

  const _StepLine({required this.isActive});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 2,
      margin: const EdgeInsets.only(left: 2, right: 2, bottom: 14),
      decoration: BoxDecoration(
        color: isActive ? AppColors.primary : AppColors.border,
        borderRadius: BorderRadius.circular(1),
      ),
    );
  }
}