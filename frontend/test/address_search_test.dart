/// Ricerca indirizzo: il primo risultato non si applica mai da solo e le
/// differenze di comune o CAP sono visibili. La riga di Dalmine è la risposta
/// vera di Nominatim a "Via Tiraboschi 10, 24121 Bergamo" (31/12/2026).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pre_ape/features/onboarding/address_picker.dart';
import 'package:pre_ape/features/onboarding/address_search.dart';
import 'package:pre_ape/features/onboarding/step1_general_data.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';

Map<String, Object?> _row(String name, Map<String, String> address) => {
      'lat': '45.6',
      'lon': '9.6',
      'display_name': name,
      'address': address,
    };

final _tiraboschi = jsonEncode([
  _row('Via Tiraboschi, Dalmine, Bergamo, 24044, Italia', {
    'road': 'Via Tiraboschi', 'suburb': 'Brembo',
    'village': 'Mariano al Brembo', 'city': 'Dalmine',
    'county': 'Bergamo', 'postcode': '24044',
  }),
  _row('Via Tiraboschi, Bergamo, 24122, Italia', {
    'road': 'Via Tiraboschi', 'city': 'Bergamo',
    'county': 'Bergamo', 'postcode': '24122',
  }),
]);

void main() {
  group('Testo scritto → comune e CAP', () {
    for (final (query, comune, cap) in <(String, String?, String?)>[
      ('Via Tiraboschi 10, 24121 Bergamo', 'Bergamo', '24121'),
      ('Via Tiraboschi 10, Bergamo', 'Bergamo', null),
      ('Via Tiraboschi 10, 24121 Bergamo (BG)', 'Bergamo', '24121'),
      ('Via Tiraboschi 10, 24121 Bergamo BG, Italia', 'Bergamo', '24121'),
      ('Via Tiraboschi, 10, Bergamo, BG', 'Bergamo', null),
      ('Via Tiraboschi, 10 Bergamo', 'Bergamo', null),
      ('Via Tiraboschi 10 Bergamo', 'Bergamo', null),
      ('Via Tiraboschi 10/A 24121 Bergamo', 'Bergamo', '24121'),
      ("Via Roma 1, Cassano d'Adda", "Cassano d'Adda", null),
      ('Via 4 Novembre 12, Reggio Emilia', 'Reggio Emilia', null),
      ('Bergamo', 'Bergamo', null),
      ('Via Roma 1', null, null),
      ('Via Roma', null, null),
      ('Via Roma, 1', null, null),
      ('', null, null),
    ]) {
      test('"$query"', () {
        final typed = parseTypedAddress(query);
        expect(typed.comune, comune);
        expect(typed.cap, cap);
      });
    }
  });

  group('Confronto', () {
    final results = parseAddressResults(_tiraboschi);

    test('provincia uguale non basta: Dalmine non è Bergamo', () {
      final typed = parseTypedAddress('Via Tiraboschi 10, 24121 Bergamo');
      expect(addressWarnings(typed, results.first), [
        'Comune diverso: hai scritto Bergamo, questo è Dalmine',
        'CAP diverso: hai scritto 24121, questo è 24044',
      ]);
      expect(addressWarnings(typed, results.last),
          ['CAP diverso: hai scritto 24121, questo è 24122']);
    });

    test('frazione, accenti, maiuscole e nomi bilingui combaciano', () {
      AddressResult at(Map<String, String> a) =>
          parseAddressResults(jsonEncode([_row('x', a)])).single;
      expect(
          comuneMatches(const TypedAddress(comune: 'mariano al brembo'),
              results.first),
          isTrue);
      expect(
          comuneMatches(const TypedAddress(comune: 'Forli'),
              at({'city': 'Forlì'})),
          isTrue);
      expect(
          comuneMatches(const TypedAddress(comune: 'Bolzano'),
              at({'city': 'Bolzano - Bozen'})),
          isTrue);
      expect(
          comuneMatches(const TypedAddress(comune: 'Cassano'),
              at({'city': 'Albese con Cassano'})),
          isFalse);
    });

    test('municipality non è il comune (Cernusco arriva con Rodano)', () {
      final r = parseAddressResults(jsonEncode([
        _row('x', {'town': 'Cernusco sul Naviglio', 'municipality': 'Rodano'}),
      ])).single;
      expect(r.comune, 'Cernusco sul Naviglio');
      expect(comuneMatches(const TypedAddress(comune: 'Rodano'), r), isFalse);
    });

    test('senza comune né CAP nel testo non ci sono avvisi', () {
      expect(
          addressWarnings(parseTypedAddress('Via Tiraboschi'), results.first),
          isEmpty);
    });

    test('chi combacia va in cima; errore di rete ≠ nessun risultato',
        () async {
      final sorted = await searchAddress(
          'Via Tiraboschi 10, Bergamo', (_) async => _tiraboschi);
      expect(sorted!.map((r) => r.comune), ['Bergamo', 'Dalmine']);
      expect(await searchAddress('x', (_) async => null), isNull);
      expect(await searchAddress('x', (_) async => '[]'), isEmpty);
      expect(await searchAddress('x', (_) async => '<html>'), isEmpty);
    });
  });

  group('Passo 1', () {
    Future<SurveyNotifier> pump(
        WidgetTester tester, List<AddressResult>? results) async {
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          addressSearchProvider.overrideWithValue((_) async => results),
        ],
        child: const MaterialApp(home: Scaffold(body: Step1GeneralData())),
      ));
      await tester.pump();
      final notifier = ProviderScope.containerOf(
              tester.element(find.byType(Step1GeneralData)))
          .read(surveyProvider);
      await tester.enterText(find.byKey(const ValueKey('address_field')),
          'Via Tiraboschi 10, 24121 Bergamo');
      await tester.tap(find.byKey(const ValueKey('address_search')));
      await tester.pumpAndSettle();
      return notifier;
    }

    testWidgets('un solo risultato in un altro comune: avvisa e non applica',
        (tester) async {
      final n =
          await pump(tester, [parseAddressResults(_tiraboschi).first]);
      expect(find.byKey(const ValueKey('address_picker')), findsOneWidget);
      expect(find.byKey(const ValueKey('address_none_in_comune')),
          findsOneWidget);
      expect(find.text('Comune diverso: hai scritto Bergamo, questo è Dalmine'),
          findsOneWidget);
      expect(n.data.address, 'Via Tiraboschi 10, 24121 Bergamo');
      expect(n.data.hasLocation, isFalse);

      await tester.tap(find.byKey(const ValueKey('address_keep_typed')));
      await tester.pumpAndSettle();
      expect(n.data.address, 'Via Tiraboschi 10, 24121 Bergamo');
      expect(n.data.hasLocation, isFalse);
    });

    testWidgets('si applica solo il risultato toccato', (tester) async {
      final n = await pump(tester, parseAddressResults(_tiraboschi));
      expect(find.byKey(const ValueKey('address_none_in_comune')),
          findsNothing);
      await tester.tap(find.byKey(const ValueKey('address_result_1')));
      await tester.pumpAndSettle();
      expect(n.data.address, 'Via Tiraboschi, Bergamo, 24122, Italia');
      expect(n.data.hasLocation, isTrue);
    });

    testWidgets('ricerca non disponibile: lo dice', (tester) async {
      await pump(tester, null);
      expect(find.textContaining('non disponibile'), findsOneWidget);
    });
  });
}
