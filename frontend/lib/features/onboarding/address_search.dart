/// Ricerca dell'indirizzo: lettura dei risultati di Nominatim e confronto con
/// quello che il tecnico ha scritto. Puro Dart (testabile senza browser); la
/// richiesta HTTP sta in `web_geolocation.dart`.
///
/// Regola: il primo risultato non si applica mai da solo. "Via Tiraboschi 10,
/// 24121 Bergamo" può tornare come prima cosa Dalmine, e il comune sbagliato
/// cambia zona climatica e classe stimata.
library;

import 'dart:convert';

/// Un indirizzo trovato.
class AddressResult {
  const AddressResult({
    required this.lat,
    required this.lng,
    required this.name,
    this.postcode,
    this.places = const [],
  });

  final double lat;
  final double lng;

  /// Indirizzo completo (`display_name` di Nominatim).
  final String name;
  final String? postcode;

  /// Comune (primo) e poi eventuali frazioni o quartieri.
  final List<String> places;

  String? get comune => places.isEmpty ? null : places.first;
}

/// Dal comune alla frazione. La provincia (`county`) resta fuori apposta:
/// "Bergamo" non deve combaciare con un indirizzo di Dalmine (provincia BG).
/// Fuori anche `municipality`: in Italia contiene unioni di comuni o comuni
/// vicini (Cernusco sul Naviglio arriva con "Rodano").
const _placeKeys = [
  'city', 'town', 'village', //
  'hamlet', 'suburb', 'quarter', 'locality',
];

/// Risposta di Nominatim `/search?format=jsonv2&addressdetails=1`; le righe
/// senza coordinate o nome vengono scartate.
List<AddressResult> parseAddressResults(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return const [];
  }
  if (decoded is! List) return const [];
  final results = <AddressResult>[];
  for (final row in decoded.whereType<Map<String, dynamic>>()) {
    final lat = double.tryParse('${row['lat']}');
    final lng = double.tryParse('${row['lon']}');
    final name = row['display_name'];
    if (lat == null || lng == null || name is! String || name.isEmpty) continue;
    if (results.any((r) => r.name == name)) continue;
    final address = row['address'];
    final parts = address is Map ? address : const <String, dynamic>{};
    results.add(AddressResult(
      lat: lat,
      lng: lng,
      name: name,
      postcode: parts['postcode'] as String?,
      places: [
        for (final key in _placeKeys)
          if (parts[key] is String) parts[key] as String,
      ],
    ));
  }
  return results;
}

/// CAP e comune riconosciuti nel testo scritto (null = non riconosciuto).
class TypedAddress {
  const TypedAddress({this.cap, this.comune});

  final String? cap;
  final String? comune;
}

final _capPattern = RegExp(r'\b\d{5}\b');
final _provincePattern =
    RegExp(r'\(\s*[A-Za-z]{2}\s*\)|(?<=\S)\s+[A-Z]{2}\s*$');
final _streetPattern = RegExp(
  r'^(via|viale|vicolo|v\.|v\.le|piazza|piazzale|piazzetta|p\.za|p\.zza|corso|'
  r'c\.so|largo|strada|str\.|contrada|localit[aà]|loc\.|frazione|fraz\.|borgo|'
  r'galleria|salita|lungomare|lungarno|lungotevere|passaggio|calle|rione)(\s|$)',
  caseSensitive: false,
);

TypedAddress parseTypedAddress(String query) {
  final cap = _capPattern.firstMatch(query)?.group(0);

  // Pulisce un pezzo da CAP e sigla di provincia: "24121 Bergamo (BG)".
  String clean(String part) => part
      .replaceAll(_capPattern, ' ')
      .replaceAll(_provincePattern, ' ')
      .replaceAll(RegExp(r'^[\s\-–]+|[\s\-–]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ');

  final parts = [
    for (final p in query.split(',')) p.trim(),
  ].where((p) => p.isNotEmpty && p.toLowerCase() != 'italia').toList();
  if (parts.isEmpty) return TypedAddress(cap: cap);

  String? comune;
  if (parts.length > 1) {
    // Dall'ultimo pezzo: salta la sigla da sola ("…, Bergamo, BG") e i civici.
    for (final part in parts.skip(1).toList().reversed) {
      if (RegExp(r'^[A-Z]{2}$').hasMatch(part)) continue;
      // "10 Bergamo" → "Bergamo"; "10" o "10/A" → niente.
      final text =
          clean(part).replaceFirst(RegExp(r'^\d+\s*(/\s*\w+)?\s*'), '');
      if (text.length < 2 || _streetPattern.hasMatch(text)) continue;
      comune = text;
      break;
    }
  }
  // Senza virgola: il comune segue il CAP o il civico ("Via Roma 1 Milano").
  if (comune == null) {
    final last = parts.join(' ');
    final afterNumber =
        RegExp(r'\d+(?:\s*/\s*\w+|[a-zA-Z]\b)?\s+(\D+)$').firstMatch(last);
    if (afterNumber != null) {
      final text = clean(afterNumber.group(1)!);
      if (text.length >= 2) comune = text;
    } else if (parts.length == 1 &&
        !_streetPattern.hasMatch(parts.single) &&
        cap == null) {
      comune = clean(parts.single); // solo il nome del paese
    }
  }
  return TypedAddress(
    cap: cap,
    comune: comune == null || comune.isEmpty ? null : comune,
  );
}

String _normalize(String s) {
  const from = 'àáâäèéêëìíîïòóôöùúûü';
  const to = 'aaaaeeeeiiiioooouuuu';
  final b = StringBuffer();
  for (final ch in s.toLowerCase().split('')) {
    final i = from.indexOf(ch);
    b.write(i >= 0 ? to[i] : ch);
  }
  return b.toString().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
}

/// Il comune scritto è quello del risultato? null = nel testo non c'è.
bool? comuneMatches(TypedAddress typed, AddressResult result) {
  final wanted = typed.comune;
  if (wanted == null) return null;
  final w = _normalize(wanted);
  // I comuni bilingui arrivano come "Bolzano - Bozen" o "Aosta/Aoste".
  return result.places.any((p) =>
      _normalize(p) == w ||
      p.split(RegExp(r'\s*/\s*|\s+-\s+')).any((s) => _normalize(s) == w));
}

/// Differenze da mostrare accanto a un risultato (vuota = tutto combacia, per
/// quello che è stato scritto).
List<String> addressWarnings(TypedAddress typed, AddressResult result) {
  final cap = typed.cap;
  final found = result.postcode;
  return [
    if (comuneMatches(typed, result) == false)
      result.comune == null
          ? 'Comune non indicato: hai scritto ${typed.comune}'
          : 'Comune diverso: hai scritto ${typed.comune}, '
              'questo è ${result.comune}',
    if (cap != null && found != null && found != cap)
      'CAP diverso: hai scritto $cap, questo è $found',
  ];
}

/// Prima i risultati che combaciano, a parità l'ordine di Nominatim.
List<AddressResult> sortByMatch(
    TypedAddress typed, List<AddressResult> results) {
  int rank(AddressResult r) =>
      (comuneMatches(typed, r) == false ? 2 : 0) +
      (addressWarnings(typed, r).any((w) => w.startsWith('CAP')) ? 1 : 0);
  final indexed = results.indexed.toList()
    ..sort((a, b) {
      final byRank = rank(a.$2).compareTo(rank(b.$2));
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });
  return [for (final (_, r) in indexed) r];
}

Uri addressSearchUri(String query) =>
    Uri.https('nominatim.openstreetmap.org', '/search', {
      'format': 'jsonv2',
      'addressdetails': '1',
      'limit': '8',
      'countrycodes': 'it',
      'accept-language': 'it',
      'q': query,
    });

/// Cerca un indirizzo con [fetch] (GET che restituisce il corpo, null se la
/// richiesta fallisce). Restituisce null solo se la ricerca non è disponibile.
Future<List<AddressResult>?> searchAddress(
  String query,
  Future<String?> Function(Uri) fetch,
) async {
  final body = await fetch(addressSearchUri(query));
  if (body == null) return null;
  return sortByMatch(parseTypedAddress(query), parseAddressResults(body));
}
