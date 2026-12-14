/// Riconoscimento vocale del browser (Web Speech API, italiano) dietro
/// un'interfaccia minima, così i test e le piattaforme senza microfono usano lo
/// stub. Su Chrome/Edge/Safari l'audio è trascritto dal browser: all'app arriva
/// solo il testo.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'speech_stub.dart' if (dart.library.js_interop) 'speech_web.dart' as impl;

abstract class SpeechInput {
  /// true se il browser offre il riconoscimento vocale.
  bool get supported;

  /// Avvia l'ascolto: [onFinal] riceve ogni frase conclusa, [onPartial] il
  /// testo provvisorio, [onEnd] quando il browser smette di ascoltare.
  void start({
    required void Function(String text) onFinal,
    void Function(String text)? onPartial,
    required void Function() onEnd,
    void Function(String error)? onError,
  });

  void stop();
}

final speechInputProvider = Provider<SpeechInput>((ref) => impl.createSpeechInput());
