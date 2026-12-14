/// Profilo dello studio, segnalazioni e controllo CENED: modelli, client API,
/// report per il cliente e dialoghi.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pre_ape/features/account/feedback_dialog.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/cened_sheet_card.dart';
import 'package:pre_ape/features/onboarding/report_builder.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/models/account.dart';
import 'package:pre_ape/models/energy.dart';
import 'package:pre_ape/services/api_client.dart';

const _png = 'data:image/png;base64,iVBORw0KGgo=';

final _result = EnergyResult.fromJson({
  'classe': 'E',
  'punteggio': 33.0,
  'metodo': 'Stima preliminare',
  'ep': {'gl_nren': 120.5},
  'assunzioni': [
    {'campo': 'anno_costruzione', 'descrizione': 'Anno di costruzione', 'valore': 1970},
  ],
});

SurveyData _survey() => SurveyData()
  ..address = 'Via Roma 1, Pavia'
  ..notes = 'Nota interna: cliente difficile'
  ..result = _result;

void main() {
  group('StudioProfile', () {
    test('fromJson pulisce i campi vuoti e toJson li omette', () {
      final p = StudioProfile.fromJson(
          {'studio_nome': ' Studio Rossi ', 'tecnico': '', 'logo': null});
      expect(p.studioNome, 'Studio Rossi');
      expect(p.tecnico, isNull);
      expect(p.toJson(), {'studio_nome': 'Studio Rossi'});
      expect(const StudioProfile().isEmpty, isTrue);
    });
  });

  test('CenedCheck.fromJson', () {
    final c = CenedCheck.fromJson({
      'ready': false,
      'format': '1.2',
      'errors': [
        {'field': 'comune', 'message': 'Comune non riconosciuto'}
      ],
      'warnings': [
        {'field': null, 'message': 'Valore di default'}
      ],
    });
    expect(c.ready, isFalse);
    expect(c.errors.single.field, 'comune');
    expect(c.warnings.single.message, 'Valore di default');
  });

  group('report', () {
    const studio = StudioProfile(
        studioNome: 'Studio <Rossi>', tecnico: 'Geom. Mario Rossi', logo: _png,
        telefono: '0382 1');

    test('report per il cliente: intestazione, firma, niente note interne', () {
      final html = buildReportHtml(_survey(), studio: studio, forClient: true);
      expect(html, contains('class="studio"'));
      expect(html, contains('Studio &lt;Rossi&gt;'));
      expect(html, contains('src="$_png"'));
      expect(html, contains('Il tecnico<br>Geom. Mario Rossi'));
      expect(html, isNot(contains('Nota interna')));
      expect(html, isNot(contains('Dati non rilevati (valori tipici usati)')));
      expect(html, contains('stimati con valori tipici'));
    });

    test('report tecnico: note e assunzioni restano, intestazione se c\'è', () {
      final html = buildReportHtml(_survey(), studio: studio);
      expect(html, contains('Nota interna'));
      expect(html, contains('Dati non rilevati (valori tipici usati)'));
      expect(html, contains('class="studio"'));
      expect(buildReportHtml(_survey()), isNot(contains('class="studio"')));
    });

    test('report per il cliente senza sigle tecniche', () {
      final html = buildReportHtml(_survey(), studio: studio, forClient: true);
      expect(html, isNot(contains('EPgl')));
      expect(html, isNot(contains('Rapporto (scala')));
      expect(html, contains('Documento predisposto da Studio &lt;Rossi&gt;'));
    });

    test('fotovoltaico 0 = No; copertura nascosta al piano intermedio', () {
      final data = _survey()
        ..building = {
          'tipologia': 'appartamento',
          'piano': 'intermedio',
          'copertura': 'terrazzo',
          'fotovoltaico_kwp': 0.0,
        };
      final html = buildReportHtml(data);
      expect(html, isNot(contains('0,0 kWp')));
      expect(html, isNot(contains('<td>Copertura</td>')));
    });

    test('report cliente: incentivo col tipo e rientro lungo spiegato', () {
      final data = SurveyData()
        ..result = EnergyResult.fromJson({
          'classe': 'E',
          'punteggio': 33.0,
          'interventi': [
            {'intervento': 'Infissi', 'classe': 'E', 'risparmio_annuo_eur': 100,
             'investimento_eur': 14000, 'incentivo_eur': 7000,
             'incentivo_tipo': 'Ecobonus', 'tempo_ritorno_anni': 140.0},
            {'intervento': 'Pompa di calore', 'classe': 'D', 'risparmio_annuo_eur': 400,
             'investimento_eur': 12000, 'incentivo_eur': 6000,
             'incentivo_tipo': 'Conto Termico 3.0', 'tempo_ritorno_netto_anni': 9.0},
          ],
        });
      final html = buildReportHtml(data, forClient: true);
      expect(html, contains('<th class="num">Incentivo</th>'));
      expect(html, contains('Conto Termico 3.0'));
      expect(html, contains('oltre 25 anni'));
      expect(html, contains('circa 9 anni'));
      expect(html, isNot(contains('oltre 15 anni')));
    });

    test('logo non immagine ignorato', () {
      final html = buildReportHtml(_survey(),
          studio: const StudioProfile(
              studioNome: 'S', logo: 'data:text/html;base64,PHNjcmlwdD4='),
          forClient: true);
      expect(html, isNot(contains('<img class="logo"')));
    });
  });

  group('ApiClient', () {
    test('getStudio / saveStudio / sendFeedback / getCenedCheck', () async {
      final calls = <http.Request>[];
      final client = ApiClient(
        baseUrl: 'http://t.test',
        client: MockClient((req) async {
          calls.add(req);
          final path = req.url.path;
          if (path.endsWith('/me/studio')) {
            return http.Response(
                req.method == 'PUT' ? req.body : '{"studio_nome":"S"}', 200);
          }
          if (path.endsWith('/feedback')) {
            return http.Response(
                jsonEncode({
                  'id': 'f1',
                  'category': 'idea',
                  'message': 'ciao',
                  'created_at': '2026-12-14T10:00:00'
                }),
                201);
          }
          return http.Response(
              jsonEncode({'ready': true, 'format': '2.0', 'errors': [], 'warnings': []}),
              200);
        }),
      )..setToken('tok');
      expect((await client.getStudio()).studioNome, 'S');
      await client.saveStudio(const StudioProfile(tecnico: 'Geom. B'));
      expect(jsonDecode(calls.last.body), {'tecnico': 'Geom. B'});
      expect(calls.last.method, 'PUT');
      final f = await client.sendFeedback(
          message: 'ciao', category: 'idea', context: 'Risultati');
      expect(f.id, 'f1');
      expect(jsonDecode(calls.last.body),
          {'category': 'idea', 'message': 'ciao', 'context': 'Risultati'});
      final check = await client.getCenedCheck('s1', '2.0');
      expect(check.ready, isTrue);
      expect(calls.last.url.path, '/api/v1/surveys/s1/cened-check');
      expect(calls.last.url.queryParameters['format'], '2.0');
    });
  });

  testWidgets('dialogo controllo CENED: errori e "Scarica comunque"',
      (tester) async {
    bool? answer;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            answer = await showDialog<bool>(
              context: context,
              builder: (_) => const CenedCheckDialog(
                check: CenedCheck(ready: false, format: '1.2', errors: [
                  CheckItem(field: 'comune', message: 'Comune non riconosciuto'),
                ], warnings: [
                  CheckItem(message: 'Valore di default'),
                ]),
              ),
            );
          },
          child: const Text('apri'),
        ),
      ),
    ));
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();
    expect(find.text('Comune non riconosciuto'), findsOneWidget);
    expect(find.text('Valore di default'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cened_check_go')));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
  });

  testWidgets('Segnala un problema invia il messaggio con la schermata',
      (tester) async {
    Map<String, dynamic>? sent;
    final api = ApiClient(
      baseUrl: 'http://t.test',
      client: MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
            jsonEncode({
              'id': 'f1',
              'category': 'problema',
              'message': sent!['message'],
              'created_at': '2026-12-14T10:00:00'
            }),
            201);
      }),
    )..setToken('tok');
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showFeedbackDialog(context,
                  screen: 'Sopralluogo – Risultati', surveyId: 's1'),
              child: const Text('apri'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('feedback_send')));
    await tester.pump();
    expect(find.text('Scrivi almeno qualche parola.'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('feedback_text')), 'Il PDF non si apre');
    await tester.tap(find.byKey(const ValueKey('feedback_send')));
    await tester.pumpAndSettle();
    expect(sent, {
      'category': 'problema',
      'message': 'Il PDF non si apre',
      'context': 'Sopralluogo – Risultati',
      'survey_id': 's1',
      'app_version': appVersion,
    });
    expect(find.text('Grazie! Segnalazione inviata.'), findsOneWidget);
  });
}
