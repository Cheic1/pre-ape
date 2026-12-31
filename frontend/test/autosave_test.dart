/// Salvataggio automatico, bozze locali e ripresa: niente si perde, niente di
/// un altro utente resta visibile, niente di più nuovo viene sovrascritto.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/draft_store.dart';
import 'package:pre_ape/features/onboarding/onboarding_page.dart';
import 'package:pre_ape/features/onboarding/survey_autosave.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/features/onboarding/survey_save.dart';
import 'package:pre_ape/features/surveys/survey_list_page.dart';
import 'package:pre_ape/models/survey.dart';
import 'package:pre_ape/services/api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _photo = 'data:image/jpeg;base64,/9j/4AAQ';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body), status,
      headers: {'content-type': 'application/json'},
    );

/// Server minimo con il controllo di versione di `PUT /surveys/{id}`.
class _Server {
  final surveys = <String, Map<String, dynamic>>{};
  final bodies = <Map<String, dynamic>>[];
  bool offline = false;
  bool expired = false;
  bool loseAnswer = false;
  Completer<void>? gate;
  int _tick = 0;

  String _now() => '2026-12-31T10:00:00.${(++_tick).toString().padLeft(6, '0')}';

  Map<String, dynamic> put(String id, Map<String, dynamic> fields) =>
      surveys[id] = {
        'id': id,
        'status': 'draft',
        'created_at': '2026-12-31T09:00:00',
        ...?surveys[id],
        ...fields,
        'updated_at': _now(),
      };

  late final api = ApiClient(
    baseUrl: 'http://autosave.test',
    client: MockClient(_handle),
  )..setToken('jwt');

  Future<http.Response> _handle(http.Request req) async {
    final parts = req.url.pathSegments; // api, v1, surveys, {id}
    if (parts[2] != 'surveys') return _json({'enabled': false}, 503);
    if (gate != null) await gate!.future;
    if (offline) throw http.ClientException('offline');
    if (expired) return _json({'detail': 'expired'}, 401);
    final id = parts.length > 3 ? parts[3] : null;
    if (req.method == 'GET') {
      if (id == null) {
        return _json(
            [for (final s in surveys.values) {...s}..remove('photos')]);
      }
      final found = surveys[id];
      return found == null ? _json({'detail': 'no'}, 404) : _json(found);
    }
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    bodies.add(body);
    if (req.method == 'POST') {
      final newId = body.remove('id') as String;
      if (surveys.containsKey(newId)) return _json({'detail': 'used'}, 409);
      final created = put(newId, body);
      created['created_at'] = created['updated_at'];
      if (loseAnswer) throw http.ClientException('risposta persa');
      return _json(created, 201);
    }
    final base = body.remove('base_updated_at');
    if (base != null && base != surveys[id]!['updated_at']) {
      return _json({'detail': 'changed'}, 409);
    }
    return _json(put(id!, body));
  }
}

void main() {
  late _Server server;
  late SurveyNotifier survey;
  final store = DraftStore();

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    server = _Server();
    survey = SurveyNotifier();
  });

  SurveyAutosave start({VoidCallback? onConflict}) => SurveyAutosave(
        survey: survey,
        api: server.api,
        store: store,
        userId: 'u-1',
        onConflict: onConflict,
      );

  group('Salvataggio automatico', () {
    testWidgets('bozza subito, server dopo la pausa, poi la bozza sparisce',
        (tester) async {
      final auto = start();
      survey.updateTitle('APE 1');
      await tester.pump(const Duration(milliseconds: 400));
      expect((await store.list('u-1')).single.label, 'APE 1');
      expect(server.bodies, isEmpty);

      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(server.surveys.values.single['title'], 'APE 1');
      expect(survey.data.surveyId, server.surveys.keys.single);
      expect(survey.dirty, isFalse);
      expect(auto.status, AutosaveStatus.saved);
      expect(await store.list('u-1'), isEmpty);
      auto.dispose();
    });

    testWidgets('aprire una pratica nuova senza scrivere non la crea',
        (tester) async {
      final auto = start();
      await tester.pump(const Duration(minutes: 1));
      expect(server.bodies, isEmpty);
      auto.dispose();
    });

    testWidgets('chi scrive senza fermarsi salva comunque entro 15 secondi',
        (tester) async {
      final auto = start();
      for (var i = 0; i < 17; i++) {
        survey.updateNotes('nota $i');
        await tester.pump(const Duration(seconds: 1));
      }
      expect(server.bodies, isNotEmpty);
      await tester.pump(const Duration(seconds: 20));
      expect(server.surveys.values.single['notes'], 'nota 16');
      expect(server.surveys, hasLength(1));
      auto.dispose();
    });

    testWidgets('senza rete la bozza resta e si riprova da solo',
        (tester) async {
      server.offline = true;
      final auto = start();
      survey.updateTitle('In cantina');
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(auto.status, AutosaveStatus.offline);
      expect((await store.list('u-1')).single.label, 'In cantina');

      server.offline = false;
      await tester.pump(const Duration(seconds: 21));
      await tester.pump();
      expect(auto.status, AutosaveStatus.saved);
      expect(await store.list('u-1'), isEmpty);
      auto.dispose();
    });

    testWidgets('modifiche durante l\'invio: seconda richiesta, non una copia',
        (tester) async {
      final auto = start();
      server.gate = Completer();
      survey.updateTitle('A');
      await tester.pump(const Duration(seconds: 4));
      survey.updateTitle('AB');
      // "Salva ed esci" mentre quello automatico è in volo: aspetta e salva
      // anche l'ultima modifica.
      final manual = survey.save(server.api);
      await tester.pump(const Duration(seconds: 1));
      server.gate!.complete();
      server.gate = null;
      await tester.pump();
      await manual;
      expect(server.surveys, hasLength(1));
      expect(server.surveys.values.single['title'], 'AB');
      expect(survey.dirty, isFalse);
      auto.dispose();
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('la risposta in ritardo non tocca la pratica aperta dopo',
        (tester) async {
      server.gate = Completer();
      survey.updateTitle('Prima');
      final late = survey.save(server.api, auto: true);
      survey.startNew();
      survey.updateTitle('Seconda');
      server.gate!.complete();
      await late;
      expect(survey.data.surveyId, isNull);
      expect(survey.data.title, 'Seconda');
      expect(survey.dirty, isTrue);
    });

    testWidgets('risposta persa: il secondo tentativo non crea un doppione',
        (tester) async {
      server.loseAnswer = true;
      final auto = start();
      survey.updateTitle('Una sola');
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(auto.status, AutosaveStatus.offline);
      server.loseAnswer = false;
      survey.updateTitle('Una sola, corretta');
      await tester.pump(const Duration(seconds: 25));
      await tester.pump();
      expect(server.surveys.values.single['title'], 'Una sola, corretta');
      expect(survey.dirty, isFalse);
      auto.dispose();
    });

    testWidgets('risposta persa e poi modificata altrove: conflitto',
        (tester) async {
      server.loseAnswer = true;
      survey.updateTitle('Qui');
      await expectLater(survey.save(server.api), throwsA(isA<ApiException>()));
      server.loseAnswer = false;
      final id = server.surveys.keys.single;
      server.put(id, {'title': 'Altrove'});
      await expectLater(
          survey.save(server.api),
          throwsA(isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)));
      expect(server.surveys[id]!['title'], 'Altrove');
      expect(survey.data.surveyId, id);
    });

    testWidgets('le foto partono solo quando cambiano', (tester) async {
      survey.updatePhoto('Facciata', _photo);
      await survey.save(server.api);
      survey.updateNotes('solo testo');
      await survey.save(server.api);
      expect(server.bodies.first['photos'], {'Facciata': _photo});
      expect(server.bodies.last.containsKey('photos'), isFalse);
      expect(server.surveys.values.single['photos'], {'Facciata': _photo});
      survey.removePhoto('Facciata');
      await survey.save(server.api);
      expect(server.bodies.last['photos'], isEmpty);
    });

    testWidgets('versione più nuova sul server: si ferma e non sovrascrive',
        (tester) async {
      survey.loadFrom(SurveyRead.fromJson(server.put('s-1', {'title': 'A'})));
      var asked = 0;
      final auto = start(onConflict: () => asked++);
      server.put('s-1', {'title': 'Dal computer'});
      survey.updateTitle('Dal telefono');
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(auto.status, AutosaveStatus.conflict);
      expect(asked, 1);
      survey.updateNotes('altro');
      await tester.pump(const Duration(minutes: 2));
      expect(server.surveys['s-1']!['title'], 'Dal computer');
      expect(server.bodies, hasLength(1));
      expect((await store.list('u-1')).single.wire['notes'], 'altro');

      survey.continueAsCopy();
      auto.resume();
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(server.surveys['s-1']!['title'], 'Dal computer');
      expect(server.surveys.values.last['title'], 'Dal telefono (copia)');
      expect(await store.list('u-1'), isEmpty);
      auto.dispose();
    });

    testWidgets('scartare le modifiche cancella anche la bozza',
        (tester) async {
      server.offline = true;
      final auto = start();
      survey.updateTitle('Via');
      await tester.pump(const Duration(seconds: 1));
      expect(await store.list('u-1'), hasLength(1));
      survey.startNew();
      await tester.pump();
      expect(await store.list('u-1'), isEmpty);
      auto.dispose();
    });
  });

  group('Bozze e utenti', () {
    SurveyDraft draft(String id, [String title = 'x']) => SurveyDraft(
        id: id, savedAt: DateTime(2026, 12, 31), wire: {'title': title});

    test('ognuno vede solo le sue', () async {
      await store.write('u-1', draft('a'));
      await store.write('u-10', draft('b'));
      expect((await store.list('u-1')).map((d) => d.id), ['a']);
    });

    test('Esci cancella tutto; la sessione scaduta no', () async {
      final auth = AuthNotifier(server.api);
      await store.write('u-1', draft('a'));
      await auth.handleUnauthorized();
      expect(await store.list('u-1'), hasLength(1));
      await auth.logout();
      expect(await store.list('u-1'), isEmpty);
    });

    test('se entra un altro utente le bozze di prima spariscono', () async {
      await store.write('u-1', draft('a'));
      Future<void> login(String id) async {
        final api = ApiClient(
          baseUrl: 'http://autosave.test',
          client: MockClient((_) async => _json({
                'access_token': 't', 'token_type': 'bearer', 'user_id': id,
                'email': '$id@example.com', 'name': id,
              })),
        );
        expect(await AuthNotifier(api).login('x@example.com', 'pw'), isTrue);
      }

      await login('u-1');
      expect(await store.list('u-1'), hasLength(1));
      await login('u-2');
      expect(await store.list('u-1'), isEmpty);
    });

    test('una bozza illeggibile viene ignorata', () async {
      SharedPreferences.setMockInitialValues({'preape.draft.u-1/a': '{rotto'});
      expect(await store.list('u-1'), isEmpty);
    });
  });

  group('Ripresa dall\'elenco', () {
    Future<ProviderContainer> pumpList(WidgetTester tester,
        {ApiClient? saveApi}) async {
      SharedPreferences.setMockInitialValues({
        'preape.token': 'jwt', 'preape.user_id': 'u-1',
        'preape.terms_accepted': true,
      });
      for (final (user, d) in _seed) {
        await store.write(user, d);
      }
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
          overrides: [apiClientProvider.overrideWithValue(server.api)]);
      addTearDown(container.dispose);
      await container.read(authProvider).restore();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SurveyListPage()),
      ));
      await tester.pumpAndSettle();
      return container;
    }

    setUp(_seed.clear);

    testWidgets('pratica mai salvata: si riprende e finisce sul server',
        (tester) async {
      _seed.add((
        'u-1',
        SurveyDraft(
          id: 'd1',
          savedAt: DateTime(2026, 12, 31),
          step: 2,
          wire: {
            'title': 'Mai salvata', 'square_meters': 95.0,
            'building': {'anno_costruzione': 1980},
          },
        )
      ));
      _seed.add(('u-2', SurveyDraft(id: 'd2', savedAt: DateTime(2026), wire: {'title': 'Di un altro'})));
      final c = await pumpList(tester);
      expect(find.textContaining('Mai salvata'), findsOneWidget);
      expect(find.textContaining('Di un altro'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('draft_resume_d1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final s = c.read(surveyProvider);
      expect(find.byType(OnboardingPage), findsOneWidget);
      expect(s.currentStep, 2);
      expect(s.data.squareMeters, 95);
      expect(s.building('anno_costruzione'), 1980);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(server.surveys.values.single['title'], 'Mai salvata');
      expect(await store.list('u-1'), isEmpty);
    });

    testWidgets('creazione riuscita ma pagina chiusa prima di saperlo: '
        'si riprende quella', (tester) async {
      final row = server.put('d1', {'title': 'Appena creata'});
      row['created_at'] = row['updated_at'];
      _seed.add((
        'u-1',
        SurveyDraft(
            id: 'd1', savedAt: DateTime(2026, 12, 31),
            wire: {'title': 'Appena creata, con una nota', 'notes': 'x'}),
      ));
      await pumpList(tester);
      await tester.tap(find.byKey(const ValueKey('draft_resume_d1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(server.surveys.keys, ['d1']);
      expect(server.surveys['d1']!['notes'], 'x');
      expect(await store.list('u-1'), isEmpty);
    });

    testWidgets('versione cambiata sul server: chiede, e la copia la salva',
        (tester) async {
      server.put('s-1', {'title': 'Nuova dal computer', 'photos': {'Facciata': _photo}});
      _seed.add((
        'u-1',
        SurveyDraft(
          id: 'd1',
          savedAt: DateTime(2026, 12, 31),
          surveyId: 's-1',
          baseVersion: '2026-12-31T08:00:00',
          wire: {'title': 'Vecchia dal telefono'},
        )
      ));
      await pumpList(tester);
      // anche toccando la pratica nell'elenco si passa dalla bozza
      await tester.tap(find.byKey(const ValueKey('survey_s-1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // sotto gira la rotella
      expect(find.byKey(const ValueKey('conflict_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('conflict_copy')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(server.surveys['s-1']!['title'], 'Nuova dal computer');
      expect(server.surveys.values.last['title'], 'Vecchia dal telefono (copia)');
      expect(server.surveys.values.last['photos'], {'Facciata': _photo});
    });

    testWidgets('salvataggio riuscito ma pagina chiusa prima di saperlo: '
        'nessuna domanda', (tester) async {
      server.put('s-1', {'title': 'Uguale', 'square_meters': 80, 'avg_height': 2.7});
      _seed.add((
        'u-1',
        SurveyDraft(
          id: 'd1', savedAt: DateTime(2026, 12, 31), surveyId: 's-1',
          baseVersion: '2026-12-31T08:00:00',
          wire: {'title': 'Uguale', 'square_meters': 80.0, 'avg_height': 2.7},
        )
      ));
      await pumpList(tester);
      await tester.tap(find.byKey(const ValueKey('draft_resume_d1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('conflict_dialog')), findsNothing);
      expect(find.byType(OnboardingPage), findsOneWidget);
      expect(await store.list('u-1'), isEmpty);
    });

    testWidgets('uscita senza rete: la bozza si tiene e ricompare',
        (tester) async {
      final c = await pumpList(tester);
      await tester.tap(find.byKey(const ValueKey('new_survey')));
      await tester.pumpAndSettle();
      server.offline = true;
      await tester.enterText(
          find.byKey(const ValueKey('survey_title')), 'Senza campo');
      await tester.tap(find.byKey(const ValueKey('wizard_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('exit_keep')));
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingPage), findsNothing);
      expect(find.textContaining('Modifiche non salvate: Senza campo'),
          findsOneWidget);
      expect(c.read(surveyProvider).dirty, isFalse);

      // "Esci" avvisa prima di cancellarla.
      await tester.tap(find.byIcon(Icons.account_circle_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Esci'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('logout_drafts')), findsOneWidget);
      await tester.tap(find.text('Esci e cancella'));
      await tester.pumpAndSettle();
      expect(await store.list('u-1'), isEmpty);
      expect(c.read(authProvider).status, AuthStatus.signedOut);
    });

    testWidgets('amministratore su pratica altrui: niente automatico, '
        'niente bozza sul suo dispositivo', (tester) async {
      final c = await pumpList(tester);
      final other = ApiClient(baseUrl: 'http://autosave.test')..setToken('x');
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(nav.push(MaterialPageRoute<void>(
        builder: (_) => ProviderScope(
          overrides: [surveySaveApiProvider.overrideWithValue(other)],
          child: const OnboardingPage(),
        ),
      )));
      await tester.pumpAndSettle();
      c.read(surveyProvider).updateTitle('Pratica di un altro');
      await tester.pump(const Duration(minutes: 1));
      expect(server.bodies, isEmpty);
      expect(await store.list('u-1'), isEmpty);
      expect(find.byKey(const ValueKey('autosave_status')), findsNothing);
    });
  });
}

final _seed = <(String, SurveyDraft)>[];
