/// Dettatura del sopralluogo: microfono finto, proposta del server, applicazione.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/dictation_dialog.dart';
import 'package:pre_ape/features/onboarding/photo_ai_card.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/models/account.dart';
import 'package:pre_ape/services/api_client.dart';
import 'package:pre_ape/services/speech/speech_input.dart';

class _FakeSpeech implements SpeechInput {
  void Function(String)? onFinal;
  void Function()? onEnd;

  @override
  bool get supported => true;

  @override
  void start({
    required void Function(String text) onFinal,
    void Function(String text)? onPartial,
    required void Function() onEnd,
    void Function(String error)? onError,
  }) {
    this.onFinal = onFinal;
    this.onEnd = onEnd;
  }

  @override
  void stop() => onEnd?.call();
}

void main() {
  test('DictationResult.fromJson e etichette dei valori', () {
    final r = DictationResult.fromJson({
      'campi': [
        {'campo': 'generatore', 'etichetta': 'Generatore', 'valore': 'caldaia_tradizionale',
         'testo': 'caldaia a metano'},
        {'campo': 'square_meters', 'etichetta': 'Superficie', 'valore': 140.0, 'fonte': 'ai'},
      ],
      'fonte': 'regole+ai',
      'avvisi': ['x'],
    });
    expect(r.campi.length, 2);
    expect(r.campi.last.isSurveyField, isTrue);
    expect(dictationValueLabel('generatore', 'caldaia_tradizionale'), 'Caldaia tradizionale');
    expect(dictationValueLabel('square_meters', 140.0), '140');
    expect(dictationValueLabel('avg_height', 2.7), '2,7');
    expect(dictationValueLabel('solare_termico', true), 'Sì');
  });

  testWidgets('detta, analizza, togli un campo e applica', (tester) async {
    Map<String, dynamic>? sent;
    final api = ApiClient(
      baseUrl: 'http://t.test',
      client: MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
            jsonEncode({
              'building': {},
              'survey': {},
              'fonte': 'regole',
              'avvisi': [],
              'campi': [
                {'campo': 'tipologia', 'etichetta': 'Tipologia', 'valore': 'villetta',
                 'testo': 'villetta'},
                {'campo': 'anno_costruzione', 'etichetta': 'Anno di costruzione',
                 'valore': 1975, 'testo': 'villetta del 1975'},
                {'campo': 'square_meters', 'etichetta': 'Superficie utile (m²)',
                 'valore': 140.0, 'testo': '140 metri quadri'},
              ],
            }),
            200);
      }),
    )..setToken('tok');
    final speech = _FakeSpeech();
    late SurveyNotifier notifier;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        speechInputProvider.overrideWithValue(speech),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            notifier = ref.watch(surveyProvider);
            return TextButton(
              onPressed: () => showDictationDialog(context),
              child: const Text('apri'),
            );
          }),
        ),
      ),
    ));
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('dictation_mic')));
    await tester.pump();
    expect(find.text('Ferma'), findsOneWidget);
    speech.onFinal!('Villetta del 1975, 140 metri quadri');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('dictation_mic')));
    await tester.pump();
    expect(find.text('Parla'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('dictation_analyze')));
    await tester.pumpAndSettle();
    expect(sent!['text'], 'Villetta del 1975, 140 metri quadri');
    expect(find.text('Tipologia: Villetta'), findsOneWidget);
    expect(find.text('Applica 3'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('dictation_field_anno_costruzione')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('dictation_apply')));
    await tester.pumpAndSettle();

    expect(notifier.data.building['tipologia'], 'villetta');
    expect(notifier.data.building.containsKey('anno_costruzione'), isFalse);
    expect(notifier.data.squareMeters, 140.0);
    expect(find.textContaining('2 campi compilati'), findsOneWidget);
  });

  test('photosForAi: prima gli slot, poi le aggiuntive, massimo 6', () {
    final s = SurveyData()
      ..photos = {'Caldaia': 'data:image/png;base64,AA', 'Rotta': 'http://x'}
      ..additionalPhotos = List.filled(8, 'data:image/jpeg;base64,BB');
    final list = photosForAi(s);
    expect(list.length, kMaxAiPhotos);
    expect(list.first.label, 'Caldaia');
    expect(list[1].label, 'Foto 1');
  });

  testWidgets('foto AI: card visibile se attiva, proposta e applicazione', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://t.test',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/foto-ai/status')) {
          return http.Response(jsonEncode({'enabled': true}), 200);
        }
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect((body['foto'] as List).single['etichetta'], 'Caldaia');
        return http.Response(
            jsonEncode({
              'fonte': 'foto',
              'osservazioni': ['Caldaia murale a condensazione'],
              'campi': [
                {'campo': 'generatore', 'etichetta': 'Generatore',
                 'valore': 'caldaia_condensazione', 'testo': 'targa', 'fonte': 'foto'},
                {'campo': 'anno_generatore', 'etichetta': 'Anno generatore',
                 'valore': 2016, 'testo': 'targa: 2016', 'fonte': 'foto'},
              ],
            }),
            200);
      }),
    )..setToken('tok');
    late SurveyNotifier notifier;
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            notifier = ref.watch(surveyProvider);
            return const SingleChildScrollView(child: PhotoAiCard());
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Compila dalle foto (AI)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_ai_run')));
    await tester.pump();
    expect(find.textContaining('Aggiungi almeno una foto'), findsOneWidget);

    notifier.updatePhoto('Caldaia', 'data:image/png;base64,AA');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('photo_ai_run')));
    await tester.pumpAndSettle();
    expect(find.text('Dati letti dalle foto'), findsOneWidget);
    expect(find.text('• Caldaia murale a condensazione'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dictation_apply')));
    await tester.pumpAndSettle();
    expect(notifier.data.building['generatore'], 'caldaia_condensazione');
    expect(notifier.data.building['anno_generatore'], 2016);
  });
}
