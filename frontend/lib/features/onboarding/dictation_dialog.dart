/// «Detta il sopralluogo»: il tecnico parla (microfono del browser) o scrive,
/// il server propone i campi riconosciuti, il tecnico sceglie quali applicare.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/energy_options.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/models/account.dart';
import 'package:pre_ape/services/api_client.dart';
import 'package:pre_ape/services/speech/speech_input.dart';

const dictationExample =
    'Es.: «Villetta del 1975 su due piani a Mortara, 140 metri quadri. Muri in mattoni '
    'forati da 30 centimetri non isolati, sottotetto, pavimento su cantina. Infissi in PVC '
    'doppio vetro. Caldaia a metano del 2008 da 24 kW, termosifoni con valvole '
    'termostatiche, acqua calda dalla caldaia. Fotovoltaico da 3 kWp.»';

/// Apre il dialogo; restituisce quanti campi sono stati applicati.
/// Con [initial] mostra subito una proposta già pronta (es. dalle foto).
Future<int> showDictationDialog(BuildContext context,
    {DictationResult? initial, String title = 'Detta il sopralluogo'}) async {
  final applied = await showDialog<int>(
    context: context,
    builder: (_) => DictationDialog(initial: initial, title: title),
  );
  if ((applied ?? 0) > 0 && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('$applied ${applied == 1 ? 'campo compilato' : 'campi compilati'}: '
          'controllali nei passi del sopralluogo.'),
      backgroundColor: AppColors.primaryDark,
    ));
  }
  return applied ?? 0;
}

/// Valore leggibile: etichetta del menu se c'è, sì/no, numeri all'italiana.
String dictationValueLabel(String campo, Object? value) {
  if (value is bool) return value ? 'Sì' : 'No';
  final opts = kBuildingOptions[campo];
  if (opts != null) {
    for (final o in opts) {
      if (o.value == value) return o.label;
    }
  }
  if (value is num) {
    final s = value == value.roundToDouble() && campo != 'avg_height'
        ? value.toInt().toString()
        : value.toString().replaceAll('.', ',');
    return s;
  }
  return value?.toString() ?? '—';
}

class DictationDialog extends ConsumerStatefulWidget {
  const DictationDialog({super.key, this.initial, this.title = 'Detta il sopralluogo'});

  final DictationResult? initial;
  final String title;

  @override
  ConsumerState<DictationDialog> createState() => _DictationDialogState();
}

class _DictationDialogState extends ConsumerState<DictationDialog> {
  final _text = TextEditingController();
  bool _listening = false;
  String _partial = '';
  bool _loading = false;
  String? _error;
  DictationResult? _result;
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial != null) {
      _result = initial;
      _selected.addAll(initial.campi.map((c) => c.campo));
    }
  }

  @override
  void dispose() {
    if (_listening) ref.read(speechInputProvider).stop();
    _text.dispose();
    super.dispose();
  }

  void _toggleMic() {
    final speech = ref.read(speechInputProvider);
    if (_listening) {
      speech.stop();
      return;
    }
    setState(() {
      _listening = true;
      _error = null;
    });
    speech.start(
      onFinal: (t) {
        if (!mounted || t.isEmpty) return;
        final sep = _text.text.isEmpty || _text.text.endsWith(' ') ? '' : '. ';
        setState(() {
          _text.text = '${_text.text}$sep$t';
          _partial = '';
        });
      },
      onPartial: (t) => mounted ? setState(() => _partial = t) : null,
      onEnd: () => mounted ? setState(() {
            _listening = false;
            _partial = '';
          }) : null,
      onError: (e) => mounted
          ? setState(() => _error = e == 'not-allowed'
              ? 'Microfono non autorizzato: consenti l\'accesso nel browser.'
              : 'Riconoscimento vocale interrotto ($e).')
          : null,
    );
  }

  Future<void> _analyze() async {
    if (_listening) ref.read(speechInputProvider).stop();
    final text = _text.text.trim();
    if (text.length < 3) {
      setState(() => _error = 'Detta o scrivi qualche dato dell\'immobile.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await ref.read(apiClientProvider).parseDictation(text);
      if (!mounted) return;
      setState(() {
        _result = r;
        _selected
          ..clear()
          ..addAll(r.campi.map((c) => c.campo));
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _apply() {
    final notifier = ref.read(surveyProvider);
    final building = <String, Object?>{};
    var count = 0;
    for (final c in _result?.campi ?? const <DictationField>[]) {
      if (!_selected.contains(c.campo)) continue;
      count++;
      final v = c.valore;
      if (c.campo == 'square_meters' && v is num) {
        notifier.updateSquareMeters(v.toDouble());
      } else if (c.campo == 'avg_height' && v is num) {
        notifier.updateAvgHeight(v.toDouble());
      } else {
        building[c.campo] = v;
      }
    }
    if (building.isNotEmpty) notifier.setBuildingAll(building);
    Navigator.of(context).pop(count);
  }

  @override
  Widget build(BuildContext context) {
    final speech = ref.watch(speechInputProvider);
    final result = _result;
    return AlertDialog(
      title: Row(children: [
        Icon(widget.initial == null ? Icons.mic_none : Icons.auto_awesome,
            color: AppColors.primary),
        const SizedBox(width: 8),
        Expanded(child: Text(widget.title)),
      ]),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: result == null ? _input(speech) : _proposal(result),
        ),
      ),
      actions: result == null
          ? [
              TextButton(
                  onPressed: () => Navigator.of(context).pop(0), child: const Text('Annulla')),
              FilledButton.icon(
                key: const ValueKey('dictation_analyze'),
                onPressed: _loading ? null : _analyze,
                icon: _loading
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.auto_fix_high),
                label: const Text('Compila i campi'),
              ),
            ]
          : [
              if (widget.initial == null)
                TextButton(
                    onPressed: () => setState(() => _result = null),
                    child: const Text('Modifica il testo'))
              else
                TextButton(
                    onPressed: () => Navigator.of(context).pop(0),
                    child: const Text('Annulla')),
              FilledButton(
                key: const ValueKey('dictation_apply'),
                onPressed: _selected.isEmpty ? null : _apply,
                child: Text('Applica ${_selected.length}'),
              ),
            ],
    );
  }

  Widget _input(SpeechInput speech) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            speech.supported
                ? 'Premi il microfono e descrivi l\'immobile come lo diresti a un collega. '
                    'Puoi anche scrivere o correggere il testo.'
                : 'Questo browser non offre la dettatura: scrivi il testo, oppure usa la '
                    'tastiera vocale del telefono (icona del microfono sulla tastiera).',
            style: AppTextStyles.bodySmall,
          ),
          const SizedBox(height: 12),
          if (speech.supported)
            Center(
              child: FilledButton.icon(
                key: const ValueKey('dictation_mic'),
                style: FilledButton.styleFrom(
                  backgroundColor: _listening ? AppColors.error : AppColors.primary,
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                ),
                onPressed: _toggleMic,
                icon: Icon(_listening ? Icons.stop : Icons.mic),
                label: Text(_listening ? 'Ferma' : 'Parla'),
              ),
            ),
          if (_partial.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_partial,
                style: AppTextStyles.bodySmall.copyWith(fontStyle: FontStyle.italic)),
          ],
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('dictation_text'),
            controller: _text,
            minLines: 4,
            maxLines: 10,
            maxLength: 4000,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: dictationExample,
              hintMaxLines: 6,
            ),
          ),
          if (_error != null)
            Text(_error!, style: AppTextStyles.bodySmall.copyWith(color: AppColors.error)),
        ],
      );

  Widget _proposal(DictationResult r) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            r.campi.isEmpty
                ? 'Nessun dato riconosciuto.'
                : 'Ho riconosciuto ${r.campi.length} dati. Togli la spunta a quelli sbagliati, '
                    'poi applica: potrai sempre correggerli nei passi del sopralluogo.',
            style: AppTextStyles.bodySmall,
          ),
          for (final o in r.osservazioni)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('• $o', style: AppTextStyles.bodySmall),
            ),
          for (final a in r.avvisi)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(a, style: AppTextStyles.bodySmall.copyWith(color: AppColors.warning)),
            ),
          const SizedBox(height: 8),
          Material(
            color: Colors.transparent,
            child: Column(children: [
              for (final c in r.campi)
                CheckboxListTile(
                  key: ValueKey('dictation_field_${c.campo}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _selected.contains(c.campo),
                  onChanged: (v) => setState(
                      () => v == true ? _selected.add(c.campo) : _selected.remove(c.campo)),
                  title: Text('${c.etichetta}: ${dictationValueLabel(c.campo, c.valore)}'),
                  subtitle: c.testo == null
                      ? (c.fonte == 'ai' ? const Text('dedotto dall\'assistente AI') : null)
                      : Text(c.fonte == 'foto' ? c.testo! : '«${c.testo}»'),
                ),
            ]),
          ),
        ],
      );
}
