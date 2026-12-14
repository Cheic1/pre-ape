/// HTTP client per l'API Pre-APE v1 – contratto: `docs/openapi.snapshot.json`.
///
/// * JWT in memoria (`_token`); la persistenza tra sessioni è compito di
///   `AuthNotifier` (shared_preferences) che lo ripristina con [setToken].
/// * Header `Authorization: Bearer <token>` su ogni chiamata autenticata.
/// * Timeout unico su ogni chiamata → [ApiTimeoutException].
/// * Error mapping del dettaglio FastAPI `{"detail": ...}`:
///   401 → [UnauthorizedException], 404 → [NotFoundException],
///   422 → [ValidationException], altro → [ApiException].
///
/// Il client è iniettabile (`http.Client`): i test usano `MockClient` e non
/// toccano la rete.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/account.dart';
import '../models/energy.dart';
import '../models/legal.dart';
import '../models/survey.dart';

/// Base class di ogni errore di API: `statusCode` 0 = nessuna risposta
/// (timeout o rete), altrimenti lo status HTTP reale.
class ApiException implements Exception {
  ApiException(this.statusCode, this.message, {this.detail});

  final int statusCode;
  final String message;

  /// Payload `detail` del backend (stringa, lista di errori di validazione...).
  final Object? detail;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// 401 – token assente/invalido/scaduto.
class UnauthorizedException extends ApiException {
  UnauthorizedException(String message, {super.detail})
      : super(401, message);
}

/// 404 – survey inesistente **oppure** non posseduto dall'utente (nessun
/// oracolo di esistenza: il contratto risponde uguale nei due casi).
class NotFoundException extends ApiException {
  NotFoundException(String message, {super.detail})
      : super(404, message);
}

/// 422 – validazione: `detail` contiene `loc`/`msg`/`type` per campo.
class ValidationException extends ApiException {
  ValidationException(String message, {super.detail})
      : super(422, message);
}

/// Nessuna risposta entro [ApiClient.timeout].
class ApiTimeoutException extends ApiException {
  ApiTimeoutException(String message) : super(0, message);
}

class ApiClient {
  ApiClient({
    http.Client? client,
    this.baseUrl = defaultBaseUrl,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  /// Backend di sviluppo locale.
  static const String defaultBaseUrl = 'http://localhost:7031';

  /// URL del backend per l'app reale:
  /// 1. `--dart-define=API_BASE_URL=https://...` se impostato in build;
  /// 2. sul web, la stessa origine della pagina (immagine Docker unica:
  ///    l'API serve anche l'app, quindi niente CORS);
  /// 3. altrimenti [defaultBaseUrl].
  static String resolveBaseUrl({required bool isWeb, Uri? pageUri}) {
    const fromDefine = String.fromEnvironment('API_BASE_URL');
    if (fromDefine.isNotEmpty) return _trimSlash(fromDefine);
    if (isWeb && pageUri != null && pageUri.hasAuthority) {
      return _trimSlash(pageUri.origin);
    }
    return defaultBaseUrl;
  }

  static String _trimSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  static const String _apiPrefix = '/api/v1';

  final http.Client _client;
  final String baseUrl;
  final Duration timeout;

  String? _token;

  /// JWT corrente, in memoria soltanto.
  String? get token => _token;

  bool get isAuthenticated => _token != null;

  void logout() => _token = null;

  /// Ripristina un JWT salvato (sessione persistente).
  void setToken(String? token) => _token = token;

  // ---------------------------------------------------------------------------
  // Auth
  // ---------------------------------------------------------------------------

  /// `POST /api/v1/auth/register` → 201 (409 se l'email è già registrata,
  /// 422 se [acceptTerms] non è `true`: Termini d'uso + DPA obbligatori).
  Future<AuthToken> register({
    required String email,
    required String password,
    String? name,
    required bool acceptTerms,
  }) {
    return _authRequest('$_apiPrefix/auth/register', <String, Object?>{
      'email': email,
      'password': password,
      if (name != null) 'name': name,
      'accept_terms': acceptTerms,
    });
  }

  /// `POST /api/v1/auth/accept-terms` → accetta la versione corrente dei
  /// Termini d'uso + DPA (utenti registrati prima di un aggiornamento).
  Future<void> acceptTerms() async {
    await _request('POST', '$_apiPrefix/auth/accept-terms',
        body: const <String, Object?>{});
  }

  /// `GET /api/v1/legal/{doc}` (doc: privacy | termini | dpa), senza auth.
  Future<LegalDocument> getLegalDocument(String doc) async {
    final json = await _request('GET', '$_apiPrefix/legal/$doc',
        authenticated: false);
    return LegalDocument.fromJson(json);
  }

  /// `POST /api/v1/auth/login` → 200 (401 se credenziali errate).
  Future<AuthToken> login({
    required String email,
    required String password,
  }) {
    return _authRequest('$_apiPrefix/auth/login', <String, Object?>{
      'email': email,
      'password': password,
    });
  }

  Future<AuthToken> _authRequest(String path, Map<String, Object?> body) async {
    final json = await _request('POST', path, body: body, authenticated: false);
    final auth = AuthToken.fromJson(json);
    _token = auth.accessToken;
    return auth;
  }

  // ---------------------------------------------------------------------------
  // Surveys
  // ---------------------------------------------------------------------------

  /// `POST /api/v1/surveys` → 201.
  Future<SurveyRead> createSurvey(SurveyCreate body) async {
    final json =
        await _request('POST', '$_apiPrefix/surveys', body: body.toJson());
    return SurveyRead.fromJson(json);
  }

  /// `GET /api/v1/surveys` → 200, survey del chiamante (più recenti prima).
  Future<List<SurveySummary>> listSurveys() async {
    final json = await _requestAny('GET', '$_apiPrefix/surveys');
    if (json is! List) {
      throw ApiException(200, 'Risposta inattesa dal server (GET /surveys)');
    }
    return json
        .whereType<Map<String, dynamic>>()
        .map(SurveySummary.fromJson)
        .toList(growable: false);
  }

  /// `DELETE /api/v1/surveys/{id}` → 204 | 404.
  Future<void> deleteSurvey(String id) async {
    await _requestAny('DELETE', '$_apiPrefix/surveys/$id');
  }

  /// `GET /api/v1/surveys/{id}` → 200 | 404.
  Future<SurveyRead> getSurvey(String id) async {
    final json = await _request('GET', '$_apiPrefix/surveys/$id');
    return SurveyRead.fromJson(json);
  }

  /// `PUT /api/v1/surveys/{id}` → 200 | 404. Update **parziale**: i campi
  /// `null` del DTO non vengono inviati e quindi non vengono cancellati.
  Future<SurveyRead> updateSurvey(String id, SurveyCreate body) async {
    final json = await _request(
      'PUT',
      '$_apiPrefix/surveys/$id',
      body: body.toJson(),
    );
    return SurveyRead.fromJson(json);
  }

  // ---------------------------------------------------------------------------
  // Energy estimate + climate data
  // ---------------------------------------------------------------------------

  /// `POST /api/v1/estimate` → stima live (nulla viene salvato). [body] ha le
  /// chiavi del sottoinsieme energetico del sopralluogo (`building`,
  /// `square_meters`, `avg_height`, `address`, `latitude`, `longitude`).
  Future<EnergyResult> estimate(Map<String, Object?> body) async {
    final json = await _request('POST', '$_apiPrefix/estimate', body: body);
    return EnergyResult.fromJson(json);
  }

  /// `GET /api/v1/advisor/status` → l'agente consulente è configurato?
  /// Qualsiasi errore = disattivato (il pulsante resta nascosto).
  Future<bool> advisorEnabled() async {
    try {
      final json = await _request('GET', '$_apiPrefix/advisor/status');
      return json['enabled'] == true;
    } on UnauthorizedException {
      rethrow;
    } on ApiException {
      return false;
    }
  }

  /// `POST /api/v1/advisor` (stesso body di [estimate]) → analisi dell'agente
  /// LLM sugli interventi. Timeout lungo: il modello può metterci un minuto.
  /// 503 = non configurato, 502 = servizio LLM non disponibile.
  Future<AdvisorResult> advisor(Map<String, Object?> body) async {
    final json = await _request('POST', '$_apiPrefix/advisor',
        body: body, timeout: const Duration(seconds: 120));
    return AdvisorResult.fromJson(json);
  }

  /// `GET /api/v1/climate/comuni?q=` → autocompletamento comuni.
  Future<List<ComuneInfo>> searchComuni(String query) async {
    final q = Uri.encodeQueryComponent(query);
    final json = await _requestAny('GET', '$_apiPrefix/climate/comuni?q=$q');
    if (json is! List) return const [];
    return json
        .whereType<Map<String, dynamic>>()
        .map(ComuneInfo.fromJson)
        .toList(growable: false);
  }

  // ---------------------------------------------------------------------------
  // Documenti catastali + scheda CENED
  // ---------------------------------------------------------------------------

  /// `POST /api/v1/surveys/{id}/documents` → 201. [kind]: `visura` |
  /// `planimetria` | `mappa` | `altro`; [contentBase64] = file in base64
  /// (senza prefisso data-URL). 413 oltre 10 MB, 415 formato non PDF/JPEG/PNG,
  /// 409 oltre 10 documenti.
  Future<DocumentMeta> uploadDocument(
    String surveyId, {
    required String kind,
    required String filename,
    required String contentBase64,
  }) async {
    final json = await _request(
      'POST',
      '$_apiPrefix/surveys/$surveyId/documents',
      body: <String, Object?>{
        'kind': kind,
        'filename': filename,
        'content_base64': contentBase64,
      },
    );
    return DocumentMeta.fromJson(json);
  }

  /// `GET /api/v1/surveys/{id}/documents` → documenti (dal più vecchio).
  Future<List<DocumentMeta>> listDocuments(String surveyId) async {
    final json =
        await _requestAny('GET', '$_apiPrefix/surveys/$surveyId/documents');
    if (json is! List) {
      throw ApiException(200, 'Risposta inattesa dal server (GET /documents)');
    }
    return json
        .whereType<Map<String, dynamic>>()
        .map(DocumentMeta.fromJson)
        .toList(growable: false);
  }

  /// `GET /api/v1/documents/{id}/content` → byte grezzi del file.
  Future<Uint8List> downloadDocument(String documentId) async =>
      (await _requestRaw('$_apiPrefix/documents/$documentId/content'))
          .bodyBytes;

  /// `GET /api/v1/surveys/{id}/cened-xml?format=2.0|1.2` → .zip con l'XML di
  /// prova, pronto per l'importazione in CENED+2.0. Il nome arriva da
  /// `Content-Disposition` (fallback `cened_<id>_<format>.zip`).
  Future<({Uint8List bytes, String filename})> downloadCenedXml(
      String surveyId, String format) async {
    final f = Uri.encodeQueryComponent(format);
    final response = await _requestRaw(
        '$_apiPrefix/surveys/$surveyId/cened-xml?format=$f');
    return (
      bytes: response.bodyBytes,
      filename: filenameFromContentDisposition(
              response.headers['content-disposition']) ??
          'cened_${surveyId}_$format.zip',
    );
  }

  /// Nome file da un header `Content-Disposition` (`filename*=UTF-8''…`
  /// RFC 5987 ha la precedenza su `filename="…"`). Null se assente.
  static String? filenameFromContentDisposition(String? header) {
    if (header == null) return null;
    final ext = RegExp(r"filename\*\s*=\s*([^']*)'[^']*'([^;]+)",
            caseSensitive: false)
        .firstMatch(header);
    if (ext != null) {
      try {
        final name = Uri.decodeComponent(ext.group(2)!.trim());
        if (name.isNotEmpty) return name;
      } catch (_) {
        // percent-encoding non valido: prova filename=
      }
    }
    final plain = RegExp(r'filename\s*=\s*"?([^";]+)"?', caseSensitive: false)
        .firstMatch(header);
    final name = plain?.group(1)?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  /// `POST /api/v1/documents/{id}/cad` → estrae (o ri-estrae con scala,
  /// altezza o calibrazione corrette) il disegno dalla planimetria.
  /// 422 se il documento non è una planimetria o non ha muri riconoscibili.
  Future<FloorPlan> extractCad(
    String documentId, {
    int? scaleDenominator,
    double? wallHeightM,
    double? metersPerPx,
  }) async {
    final json = await _request(
      'POST',
      '$_apiPrefix/documents/$documentId/cad',
      body: <String, Object?>{
        if (scaleDenominator != null) 'scale_denominator': scaleDenominator,
        if (wallHeightM != null) 'wall_height_m': wallHeightM,
        if (metersPerPx != null) 'meters_per_px': metersPerPx,
      },
    );
    return FloorPlan.fromJson(json);
  }

  /// `GET /api/v1/documents/{id}/cad` → ultimo disegno estratto (404 se mai).
  Future<FloorPlan> getCad(String documentId) async =>
      FloorPlan.fromJson(
          await _request('GET', '$_apiPrefix/documents/$documentId/cad'));

  /// `GET /api/v1/documents/{id}/cad.{dxf|obj}` → file CAD da scaricare.
  Future<({Uint8List bytes, String filename})> downloadCad(
      String documentId, String format) async {
    final response =
        await _requestRaw('$_apiPrefix/documents/$documentId/cad.$format');
    return (
      bytes: response.bodyBytes,
      filename: filenameFromContentDisposition(
              response.headers['content-disposition']) ??
          'planimetria_cad.$format',
    );
  }

  /// `DELETE /api/v1/documents/{id}` → 204 | 404.
  Future<void> deleteDocument(String documentId) async {
    await _requestAny('DELETE', '$_apiPrefix/documents/$documentId');
  }

  /// `GET /api/v1/surveys/{id}/cened-sheet` → scheda CENED (dati salvati).
  Future<CenedSheet> getCenedSheet(String surveyId) async {
    final json =
        await _request('GET', '$_apiPrefix/surveys/$surveyId/cened-sheet');
    return CenedSheet.fromJson(json);
  }

  /// `GET /api/v1/surveys/{id}/cened-check?format=` → errori e avvisi da
  /// vedere prima di scaricare il file CENED.
  Future<CenedCheck> getCenedCheck(String surveyId, String format) async {
    final f = Uri.encodeQueryComponent(format);
    final json = await _request(
        'GET', '$_apiPrefix/surveys/$surveyId/cened-check?format=$f');
    return CenedCheck.fromJson(json);
  }

  // ---------------------------------------------------------------------------
  // Studio e segnalazioni
  // ---------------------------------------------------------------------------

  /// `GET /api/v1/me/studio` → intestazione dello studio per il report.
  Future<StudioProfile> getStudio() async =>
      StudioProfile.fromJson(await _request('GET', '$_apiPrefix/me/studio'));

  /// `PUT /api/v1/me/studio` (sostituisce tutto il profilo).
  Future<StudioProfile> saveStudio(StudioProfile profile) async =>
      StudioProfile.fromJson(await _request('PUT', '$_apiPrefix/me/studio',
          body: profile.toJson()));

  /// `POST /api/v1/feedback` («Segnala un problema»).
  /// Testo dettato → proposta di campi del sopralluogo (`POST /dettatura`).
  Future<DictationResult> parseDictation(String text, {bool useAi = true}) async =>
      DictationResult.fromJson(await _request('POST', '$_apiPrefix/dettatura',
          body: {'text': text, 'use_ai': useAi}));

  /// true se il server ha un modello AI con visione per le foto.
  Future<bool> fotoAiEnabled() async =>
      (await _request('GET', '$_apiPrefix/foto-ai/status'))['enabled'] == true;

  /// Foto (etichetta, data-URL) → proposta di campi (`POST /foto-ai`).
  Future<DictationResult> analyzePhotos(List<({String label, String dataUrl})> photos) async =>
      DictationResult.fromJson(await _request('POST', '$_apiPrefix/foto-ai',
          body: {
            'foto': [
              for (final p in photos) {'data_url': p.dataUrl, 'etichetta': p.label},
            ],
          },
          timeout: const Duration(seconds: 120)));

  Future<FeedbackItem> sendFeedback({
    required String message,
    String category = 'problema',
    String? context,
    String? surveyId,
    String? appVersion,
  }) async =>
      FeedbackItem.fromJson(await _request('POST', '$_apiPrefix/feedback', body: {
        'category': category,
        'message': message,
        if (context != null) 'context': context,
        if (surveyId != null) 'survey_id': surveyId,
        if (appVersion != null) 'app_version': appVersion,
      }));

  // ---------------------------------------------------------------------------
  // Transport
  // ---------------------------------------------------------------------------

  Map<String, String> _headers({required bool authenticated}) => <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (authenticated && _token != null) 'Authorization': 'Bearer $_token',
      };

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Object? body,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    final payload = await _requestAny(
      method,
      path,
      body: body,
      authenticated: authenticated,
      timeout: timeout,
    );
    if (payload is Map<String, dynamic>) return payload;
    throw ApiException(200, 'Risposta non JSON dal server ($method $path)');
  }

  /// Come [_request] ma restituisce il JSON grezzo (lista, mappa o `null`
  /// per le risposte vuote, es. 204).
  Future<Object?> _requestAny(
    String method,
    String path, {
    Object? body,
    bool authenticated = true,
    Duration? timeout,
  }) async {
    final limit = timeout ?? this.timeout;
    final uri = Uri.parse('$baseUrl$path');
    final headers = _headers(authenticated: authenticated);
    final encoded = body == null ? null : jsonEncode(body);

    final Future<http.Response> pending;
    if (method == 'GET') {
      pending = _client.get(uri, headers: headers);
    } else if (method == 'POST') {
      pending = _client.post(uri, headers: headers, body: encoded);
    } else if (method == 'PUT') {
      pending = _client.put(uri, headers: headers, body: encoded);
    } else if (method == 'DELETE') {
      pending = _client.delete(uri, headers: headers);
    } else {
      throw ApiException(0, 'Metodo non supportato: $method');
    }

    final http.Response response;
    try {
      response = await pending.timeout(limit);
    } on TimeoutException {
      throw ApiTimeoutException(
        'Nessuna risposta da $baseUrl$path entro ${_formatTimeout(limit)}',
      );
    } on http.ClientException catch (e) {
      throw ApiException(0, 'Errore di rete: ${e.message}');
    }

    Object? payload;
    if (response.body.isNotEmpty) {
      try {
        payload = jsonDecode(response.body) as Object?;
      } on FormatException {
        throw ApiException(
          response.statusCode,
          'Risposta non JSON dal server ($method $path)',
        );
      }
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return payload;
    }
    throw _exceptionFor(response.statusCode, payload);
  }

  /// GET autenticato che restituisce la risposta grezza (download file);
  /// stessi timeout/mappatura errori di [_requestAny].
  Future<http.Response> _requestRaw(String path) async {
    final uri = Uri.parse('$baseUrl$path');
    final headers = <String, String>{
      'Accept': '*/*',
      if (_token != null) 'Authorization': 'Bearer $_token',
    };
    final http.Response response;
    try {
      response = await _client.get(uri, headers: headers).timeout(timeout);
    } on TimeoutException {
      throw ApiTimeoutException(
        'Nessuna risposta da $baseUrl$path entro ${_formatTimeout(timeout)}',
      );
    } on http.ClientException catch (e) {
      throw ApiException(0, 'Errore di rete: ${e.message}');
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response;
    }
    Object? payload;
    try {
      payload = response.body.isEmpty ? null : jsonDecode(response.body);
    } on FormatException {
      payload = null;
    }
    throw _exceptionFor(response.statusCode, payload);
  }

  String _formatTimeout(Duration d) =>
      d.inSeconds >= 1 ? '${d.inSeconds}s' : '${d.inMilliseconds}ms';

  /// Mappa gli status del contratto su eccezioni tipizzate.
  ApiException _exceptionFor(int status, Object? payload) {
    final Object? detail = payload is Map ? payload['detail'] : payload;
    final String message = _messageFor(status, detail);
    if (status == 401) return UnauthorizedException(message, detail: detail);
    if (status == 404) return NotFoundException(message, detail: detail);
    if (status == 422) return ValidationException(message, detail: detail);
    return ApiException(status, message, detail: detail);
  }

  /// Messaggi del server (in inglese nel contratto) mostrati in italiano.
  static const Map<String, String> italianDetails = {
    'Incorrect email or password': 'Email o password non corretti',
    'Email already registered': 'Esiste già un account con questa email',
    'Not authenticated': 'Sessione scaduta: accedi di nuovo',
    'Survey not found': 'Sopralluogo non trovato',
    'Document not found': 'Documento non trovato',
    'Rate limit exceeded for auth endpoints':
        'Troppi tentativi: riprova tra un minuto',
    'Request body too large': 'Dati troppo grandi da inviare (foto troppo pesanti?)',
    'Too many reports today': 'Troppe segnalazioni oggi: riprova domani',
    'Admin only': 'Riservato all\'amministratore',
  };

  String _messageFor(int status, Object? detail) {
    if (detail is String && detail.isNotEmpty) {
      return italianDetails[detail] ?? detail;
    }
    if (detail is List) {
      final errors = detail
          .whereType<Map>()
          .map((e) => e['msg']?.toString() ?? e.toString())
          .join('; ');
      if (errors.isNotEmpty) return errors;
    }
    return 'Errore HTTP $status';
  }
}
