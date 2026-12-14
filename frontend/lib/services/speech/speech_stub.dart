import 'speech_input.dart';

SpeechInput createSpeechInput() => _NoSpeech();

class _NoSpeech implements SpeechInput {
  @override
  bool get supported => false;

  @override
  void start({
    required void Function(String text) onFinal,
    void Function(String text)? onPartial,
    required void Function() onEnd,
    void Function(String error)? onError,
  }) =>
      onEnd();

  @override
  void stop() {}
}
