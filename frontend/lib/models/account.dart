/// Profilo dello studio (`/me/studio`), segnalazioni (`/feedback`) e
/// controllo dei dati prima dell'export CENED (`/surveys/{id}/cened-check`).
library;

String? _s(Object? v) {
  final s = (v as String?)?.trim();
  return s == null || s.isEmpty ? null : s;
}

/// Dati dello studio stampati nell'intestazione del report per il cliente.
class StudioProfile {
  const StudioProfile({
    this.studioNome,
    this.tecnico,
    this.albo,
    this.indirizzo,
    this.telefono,
    this.email,
    this.piva,
    this.logo,
  });

  final String? studioNome;
  final String? tecnico;
  final String? albo;
  final String? indirizzo;
  final String? telefono;
  final String? email;
  final String? piva;

  /// data-URL PNG/JPEG/WebP (≤ 400.000 caratteri) o null.
  final String? logo;

  static const maxLogoChars = 400000;

  bool get isEmpty =>
      studioNome == null &&
      tecnico == null &&
      albo == null &&
      indirizzo == null &&
      telefono == null &&
      email == null &&
      piva == null &&
      logo == null;

  factory StudioProfile.fromJson(Map<String, dynamic> json) => StudioProfile(
        studioNome: _s(json['studio_nome']),
        tecnico: _s(json['tecnico']),
        albo: _s(json['albo']),
        indirizzo: _s(json['indirizzo']),
        telefono: _s(json['telefono']),
        email: _s(json['email']),
        piva: _s(json['piva']),
        logo: _s(json['logo']),
      );

  Map<String, Object?> toJson() => {
        if (studioNome != null) 'studio_nome': studioNome,
        if (tecnico != null) 'tecnico': tecnico,
        if (albo != null) 'albo': albo,
        if (indirizzo != null) 'indirizzo': indirizzo,
        if (telefono != null) 'telefono': telefono,
        if (email != null) 'email': email,
        if (piva != null) 'piva': piva,
        if (logo != null) 'logo': logo,
      };
}

class CheckItem {
  const CheckItem({this.field, required this.message});

  final String? field;
  final String message;

  factory CheckItem.fromJson(Map<String, dynamic> json) => CheckItem(
        field: json['field'] as String?,
        message: (json['message'] as String?) ?? '',
      );
}

/// Esito di `GET /surveys/{id}/cened-check`: `errors` bloccano l'import in
/// CENED, `warnings` sono valori di default o dati da inserire a mano.
class CenedCheck {
  const CenedCheck({
    required this.ready,
    required this.format,
    this.errors = const [],
    this.warnings = const [],
  });

  final bool ready;
  final String format;
  final List<CheckItem> errors;
  final List<CheckItem> warnings;

  static List<CheckItem> _items(Object? raw) => [
        for (final e in (raw as List?) ?? const [])
          CheckItem.fromJson(e as Map<String, dynamic>),
      ];

  factory CenedCheck.fromJson(Map<String, dynamic> json) => CenedCheck(
        ready: json['ready'] == true,
        format: (json['format'] as String?) ?? '1.2',
        errors: _items(json['errors']),
        warnings: _items(json['warnings']),
      );
}

/// Segnalazione salvata (risposta di `POST /feedback` e `GET /admin/feedback`).
class FeedbackItem {
  const FeedbackItem({
    required this.id,
    required this.category,
    required this.message,
    this.context,
    this.surveyId,
    this.appVersion,
    this.userEmail,
    this.createdAt,
  });

  final String id;
  final String category;
  final String message;
  final String? context;
  final String? surveyId;
  final String? appVersion;
  final String? userEmail;
  final DateTime? createdAt;

  factory FeedbackItem.fromJson(Map<String, dynamic> json) => FeedbackItem(
        id: json['id'] as String,
        category: json['category'] as String? ?? 'altro',
        message: json['message'] as String? ?? '',
        context: json['context'] as String?,
        surveyId: json['survey_id'] as String?,
        appVersion: json['app_version'] as String?,
        userEmail: json['user_email'] as String?,
        createdAt: DateTime.tryParse(json['created_at'] as String? ?? ''),
      );
}

/// Un campo proposto dalla dettatura (`POST /dettatura`).
class DictationField {
  const DictationField({
    required this.campo,
    required this.etichetta,
    required this.valore,
    this.testo,
    this.fonte = 'regole',
  });

  factory DictationField.fromJson(Map<String, dynamic> j) => DictationField(
        campo: j['campo'] as String,
        etichetta: j['etichetta'] as String? ?? j['campo'] as String,
        valore: j['valore'],
        testo: j['testo'] as String?,
        fonte: j['fonte'] as String? ?? 'regole',
      );

  final String campo;
  final String etichetta;
  final Object? valore;
  final String? testo;
  final String fonte;

  /// Campi fuori dal blocco `building`.
  bool get isSurveyField => campo == 'square_meters' || campo == 'avg_height';
}

/// Proposta della dettatura: niente è salvato finché il tecnico non applica.
class DictationResult {
  const DictationResult({
    required this.campi,
    this.fonte = 'regole',
    this.avvisi = const [],
    this.osservazioni = const [],
  });

  factory DictationResult.fromJson(Map<String, dynamic> j) => DictationResult(
        campi: [
          for (final c in (j['campi'] as List? ?? const []))
            DictationField.fromJson(Map<String, dynamic>.from(c as Map)),
        ],
        fonte: j['fonte'] as String? ?? 'regole',
        avvisi: [for (final a in (j['avvisi'] as List? ?? const [])) a.toString()],
        osservazioni: [for (final o in (j['osservazioni'] as List? ?? const [])) o.toString()],
      );

  final List<DictationField> campi;
  final String fonte;
  final List<String> avvisi;

  /// Note dell'analisi foto (es. «caldaia murale a condensazione»).
  final List<String> osservazioni;
}
