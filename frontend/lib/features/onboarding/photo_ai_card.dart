/// «Compila dalle foto»: l'AI con visione legge targa della caldaia, infissi,
/// muri e facciata dalle foto del sopralluogo (o da 4 fotogrammi di un video)
/// e propone i campi; il tecnico sceglie cosa applicare.
library;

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
List<({String label, String dataUrl})> photosForAi(SurveyData s) => [
      for (final e in s.photos.entries)
        if (e.value.startsWith('data:image/')) (label: e.key, dataUrl: e.value),
      for (var i = 0; i < s.additionalPhotos.length; i++)
        (label: 'Foto ${i + 1}', dataUrl: s.additionalPhotos[i]),
    ].take(kMaxAiPhotos).toList(growable: false);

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
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<void> _video() async {
    final frames = await pickVideoFrames();
    if (!mounted) return;
    if (frames == null || frames.isEmpty) {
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
    if (!enabled) return const SizedBox.shrink();
    final photos = photosForAi(ref.watch(surveyProvider).data);
    return SectionCard(
      title: 'Compila dalle foto (AI)',
      icon: Icons.auto_awesome,
      children: [
        Text(
          'L\'assistente legge targa della caldaia, infissi, muri e facciata e propone i '
          'campi del sopralluogo. Controlli tu cosa applicare.',
          style: AppTextStyles.bodySmall,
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
