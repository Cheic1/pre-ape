/// «Compila dalle foto»: l'AI con visione legge targa della caldaia, infissi,
/// muri e facciata dalle foto del sopralluogo (o da 4 fotogrammi di un video)
/// e propone i campi; il tecnico sceglie cosa applicare.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/dictation_dialog.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/features/onboarding/wizard_widgets.dart';
import 'package:pre_ape/services/api_client.dart';
import 'package:pre_ape/features/web/web_file_picker_stub.dart'
    if (dart.library.js_interop) 'package:pre_ape/features/web/web_file_picker.dart';

const kMaxAiPhotos = 6;

final fotoAiEnabledProvider = FutureProvider.autoDispose<bool>((ref) async {
  try {
    return await ref.watch(apiClientProvider).fotoAiEnabled();
  } on Object {
    return false;
  }
});

/// Foto del sopralluogo da mandare all'AI: prima gli slot guidati (con la loro
/// etichetta), poi le foto aggiuntive, al massimo [kMaxAiPhotos].
List<({String label, String dataUrl})> photosForAi(SurveyData s) =>
    allSurveyPhotos(s).take(kMaxAiPhotos).toList(growable: false);

List<({String label, String dataUrl})> allSurveyPhotos(SurveyData s) => [
      for (final e in s.photos.entries)
        if (e.value.startsWith('data:image/')) (label: e.key, dataUrl: e.value),
      for (var i = 0; i < s.additionalPhotos.length; i++)
        (label: 'Foto ${i + 1}', dataUrl: s.additionalPhotos[i]),
    ];

class PhotoAiCard extends ConsumerStatefulWidget {
  const PhotoAiCard({super.key});

  @override
  ConsumerState<PhotoAiCard> createState() => _PhotoAiCardState();
}

class _PhotoAiCardState extends ConsumerState<PhotoAiCard> {
  bool _busy = false;
  String? _error;

  Future<void> _run(List<({String label, String dataUrl})> photos) async {
    if (photos.isEmpty) {
      setState(() => _error = 'Aggiungi almeno una foto (es. la targa della caldaia).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref.read(apiClientProvider).analyzePhotos(photos);
      if (!mounted) return;
      setState(() => _busy = false);
      await showDictationDialog(context, initial: result, title: 'Dati letti dalle foto');
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Object {
      // timeout, rete, risposta non leggibile: mai un errore muto
      if (mounted) {
        setState(() => _error =
            'Analisi non riuscita (connessione lenta o servizio non raggiungibile). Riprova tra poco.');
      }
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _video() async {
    final frames = await pickVideoFrames();
    if (!mounted || frames == null) return; // annullato
    if (frames.isEmpty) {
      setState(() => _error = 'Video non leggibile: prova un video più breve (MP4 o MOV).');
      return;
    }
    await _run([
      for (var i = 0; i < frames.length; i++) (label: 'Fotogramma ${i + 1}', dataUrl: frames[i]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(fotoAiEnabledProvider).valueOrNull ?? false;
    if (!enabled) {
      return Padding(
        key: const ValueKey('photo_ai_off'),
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(
          'La lettura automatica delle foto non è attiva su questo server. Puoi dettare i dati '
          'con il microfono in alto.',
          style: AppTextStyles.bodySmall.copyWith(color: AppColors.textSecondary),
        ),
      );
    }
    final data = ref.watch(surveyProvider).data;
    final photos = photosForAi(data);
    final total = allSurveyPhotos(data).length;
    return SectionCard(
      title: 'Compila dalle foto (AI)',
      icon: Icons.auto_awesome,
      children: [
        Text(
          'L\'assistente legge targa della caldaia, infissi, muri e facciata e propone i '
          'campi del sopralluogo. Controlli tu cosa applicare.',
          style: AppTextStyles.bodySmall,
        ),
        const SizedBox(height: 6),
        Text(
          'Le foto vengono inviate al servizio di intelligenza artificiale scelto dallo studio. '
          'Evita foto con persone, documenti o dati personali.',
          key: const ValueKey('photo_ai_privacy'),
          style: AppTextStyles.bodySmall.copyWith(color: AppColors.textSecondary),
        ),
        if (total > kMaxAiPhotos)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Hai $total foto: l\'assistente ne legge al massimo $kMaxAiPhotos, prima quelle '
              'guidate (targa, infissi, facciata…).',
              key: const ValueKey('photo_ai_limit'),
              style: AppTextStyles.bodySmall.copyWith(color: AppColors.warning),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            key: const ValueKey('photo_ai_run'),
            onPressed: _busy ? null : () => _run(photos),
            icon: _busy
                ? const SizedBox(
                    width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.auto_awesome),
            label: Text(photos.isEmpty ? 'Analizza le foto' : 'Analizza ${photos.length} foto'),
          ),
          if (kIsWeb)
            OutlinedButton.icon(
              key: const ValueKey('photo_ai_video'),
              onPressed: _busy ? null : _video,
              icon: const Icon(Icons.videocam_outlined),
              label: const Text('Da un video'),
            ),
        ]),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!,
                style: AppTextStyles.bodySmall.copyWith(color: AppColors.error)),
          ),
      ],
    );
  }
}
