import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'speech_input.dart';

SpeechInput createSpeechInput() => _BrowserSpeech();

class _BrowserSpeech implements SpeechInput {
  JSObject? _rec;

  JSFunction? get _ctor {
    for (final name in ['SpeechRecognition', 'webkitSpeechRecognition']) {
      if (globalContext.has(name)) return globalContext[name] as JSFunction;
    }
    return null;
  }

  @override
  bool get supported => _ctor != null;

  @override
  void start({
    required void Function(String text) onFinal,
    void Function(String text)? onPartial,
    required void Function() onEnd,
    void Function(String error)? onError,
  }) {
    final ctor = _ctor;
    if (ctor == null) {
      onEnd();
      return;
    }
    final rec = ctor.callAsConstructor<JSObject>();
    rec['lang'] = 'it-IT'.toJS;
    rec['continuous'] = true.toJS;
    rec['interimResults'] = true.toJS;
    rec['onresult'] = ((JSObject event) {
      final results = event['results'] as JSObject;
      final from = (event['resultIndex'] as JSNumber).toDartInt;
      final count = (results['length'] as JSNumber).toDartInt;
      final interim = StringBuffer();
      for (var i = from; i < count; i++) {
        final result = results.callMethod<JSObject>('item'.toJS, i.toJS);
        final alt = result.callMethod<JSObject>('item'.toJS, 0.toJS);
        final text = (alt['transcript'] as JSString).toDart;
        if ((result['isFinal'] as JSBoolean).toDart) {
          onFinal(text.trim());
        } else {
          interim.write(text);
        }
      }
      onPartial?.call(interim.toString());
    }).toJS;
    rec['onerror'] = ((JSObject event) {
      final code = event['error']?.dartify();
      onError?.call(code is String ? code : 'errore');
    }).toJS;
    rec['onend'] = (() {
      _rec = null;
      onEnd();
    }).toJS;
    rec.callMethod<JSAny?>('start'.toJS);
    _rec = rec;
  }

  @override
  void stop() => _rec?.callMethod<JSAny?>('stop'.toJS);
}
