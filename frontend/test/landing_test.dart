/// Pagina di presentazione prima del login.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/auth/login_page.dart';
import 'package:pre_ape/features/landing/landing_page.dart';
import 'package:pre_ape/main.dart';
import 'package:pre_ape/services/api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _base = 'http://landing.test';

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

/// API finta: documenti legali completi o no; registra le richieste.
ApiClient _api(List<http.Request> seen, {required bool legalComplete}) =>
    ApiClient(
      baseUrl: _base,
      client: MockClient((req) async {
        seen.add(req);
        if (req.url.path.startsWith('/api/v1/legal/')) {
          return _json({
            'doc': req.url.pathSegments.last,
            'title': 'Documento',
            'version': '2026-10-19',
            'markdown': '# Documento',
            'complete': legalComplete,
          });
        }
        return _json(<Object>[]);
      }),
    );

Future<void> _pumpGate(WidgetTester tester, ApiClient api,
    {Size size = const Size(400, 860)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [apiClientProvider.overrideWithValue(api)],
    child: const MaterialApp(home: AuthGate()),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('da disconnessi si vede la presentazione con la nota APE',
      (tester) async {
    await _pumpGate(tester, _api([], legalComplete: false));
    expect(find.byType(LandingPage), findsOneWidget);
    expect(find.byType(LoginPage), findsNothing);
    expect(find.byKey(const ValueKey('landing_disclaimer')), findsOneWidget);
    expect(find.textContaining("non sostituisce l'APE", findRichText: true),
        findsOneWidget);
    expect(find.byKey(const ValueKey('landing_privacy')), findsOneWidget);
    expect(find.byKey(const ValueKey('landing_termini')), findsOneWidget);
  });

  testWidgets('anche su schermo largo (computer) senza overflow', (tester) async {
    await _pumpGate(tester, _api([], legalComplete: false),
        size: const Size(1280, 900));
    expect(find.byType(LandingPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Accedi → login, freccia → di nuovo la presentazione',
      (tester) async {
    await _pumpGate(tester, _api([], legalComplete: false));
    await _tap(tester, const ValueKey('landing_login'));
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.text('Accedi'), findsWidgets);
    expect(find.text('Crea il tuo account'), findsNothing);

    await _tap(tester, const ValueKey('login_back'));
    expect(find.byType(LandingPage), findsOneWidget);
  });

  testWidgets('Prova gratis con documenti legali incompleti: niente '
      'registrazione, solo il messaggio con il contatto', (tester) async {
    final seen = <http.Request>[];
    await _pumpGate(tester, _api(seen, legalComplete: false));
    await _tap(tester, const ValueKey('landing_try_free'));

    expect(find.byKey(const ValueKey('landing_trial_dialog')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('landing_trial_dialog')),
            matching: find.textContaining(kLandingContatto)),
        findsOneWidget);
    expect(find.byType(LoginPage), findsNothing);
    expect(seen.where((r) => r.url.path.startsWith('/api/v1/auth/')), isEmpty);

    await tester.tap(find.text('Chiudi'));
    await tester.pumpAndSettle();
    expect(find.byType(LandingPage), findsOneWidget);
  });

  testWidgets('Prova gratis con documenti completi → modulo di registrazione',
      (tester) async {
    await _pumpGate(tester, _api([], legalComplete: true));
    await _tap(tester, const ValueKey('landing_try_free'));
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.text('Crea il tuo account'), findsOneWidget);
  });

  testWidgets('legal non raggiungibile → registrazione chiusa', (tester) async {
    final api = ApiClient(
      baseUrl: _base,
      client: MockClient((_) async => _json({'detail': 'errore'}, 500)),
    );
    await _pumpGate(tester, api);
    await _tap(tester, const ValueKey('landing_try_free'));
    expect(find.byKey(const ValueKey('landing_trial_dialog')), findsOneWidget);
    expect(find.byType(LoginPage), findsNothing);
  });
}
