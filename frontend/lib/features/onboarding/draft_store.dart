/// Bozze locali del sopralluogo: le modifiche non ancora arrivate al server,
/// scritte su questo dispositivo (localStorage sul web) per ritrovarle se la
/// pagina si chiude o manca la rete.
///
/// Le chiavi contengono l'id utente: ognuno vede solo le sue. "Esci" cancella
/// tutto ([clearAll]); l'accesso di un altro utente cancella quelle rimaste
/// ([clearOthers]). Alla scadenza della sessione restano, così chi rientra
/// ritrova il lavoro.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Modifiche non salvate di una pratica.
class SurveyDraft {
  const SurveyDraft({
    required this.id,
    required this.savedAt,
    required this.wire,
    this.surveyId,
    this.baseVersion,
    this.step = 1,
    this.photosMissing = false,
  });

  /// Chiave locale della bozza. Per una pratica nuova è anche l'id con cui
  /// verrà creata sul server: se la creazione era riuscita la si ritrova.
  final String id;
  final DateTime savedAt;

  /// Pratica sul server; null se non è mai stata salvata.
  final String? surveyId;

  /// `updated_at` del server da cui sono partite le modifiche.
  final String? baseVersion;
  final int step;

  /// Corpo del salvataggio (`SurveyCreate.toJson`). Le foto ci sono solo se
  /// cambiate rispetto al server.
  final Map<String, dynamic> wire;

  /// True se le foto nuove non entravano nello spazio del browser.
  final bool photosMissing;

  String get label {
    for (final key in ['title', 'client_name', 'address']) {
      final v = wire[key];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return 'Sopralluogo senza titolo';
  }

  /// Copia senza foto, per quando lo spazio non basta.
  SurveyDraft withoutPhotos() => SurveyDraft(
        id: id,
        savedAt: savedAt,
        surveyId: surveyId,
        baseVersion: baseVersion,
        step: step,
        photosMissing: true,
        wire: {...wire}
          ..remove('photos')
          ..remove('additional_photos'),
      );

  bool get hasPhotos =>
      wire.containsKey('photos') || wire.containsKey('additional_photos');

  Map<String, Object?> toJson() => {
        'id': id,
        'saved_at': savedAt.toUtc().toIso8601String(),
        'survey_id': surveyId,
        'base_version': baseVersion,
        'step': step,
        'photos_missing': photosMissing,
        'wire': wire,
      };

  static SurveyDraft? tryParse(String? source) {
    if (source == null) return null;
    try {
      final j = jsonDecode(source) as Map<String, dynamic>;
      return SurveyDraft(
        id: j['id'] as String,
        savedAt: DateTime.parse(j['saved_at'] as String),
        surveyId: j['survey_id'] as String?,
        baseVersion: j['base_version'] as String?,
        step: (j['step'] as num?)?.toInt() ?? 1,
        photosMissing: j['photos_missing'] == true,
        wire: j['wire'] as Map<String, dynamic>,
      );
    } catch (_) {
      return null; // bozza illeggibile: come se non ci fosse
    }
  }
}

class DraftStore {
  DraftStore({Future<SharedPreferences> Function()? prefs})
      : _prefs = prefs ?? SharedPreferences.getInstance;

  static const _prefix = 'preape.draft.';

  final Future<SharedPreferences> Function() _prefs;

  static String _userPrefix(String userId) => '$_prefix$userId/';
  static String _key(String userId, String draftId) =>
      '${_userPrefix(userId)}$draftId';

  /// False se lo spazio è finito o la memoria del browser non è disponibile.
  Future<bool> write(String userId, SurveyDraft draft) async {
    try {
      final prefs = await _prefs();
      return await prefs.setString(
          _key(userId, draft.id), jsonEncode(draft.toJson()));
    } catch (_) {
      return false;
    }
  }

  /// Bozze dell'utente, la più recente per prima.
  Future<List<SurveyDraft>> list(String userId) async {
    try {
      final prefs = await _prefs();
      return [
        for (final key in prefs.getKeys())
          if (key.startsWith(_userPrefix(userId)))
            if (SurveyDraft.tryParse(prefs.getString(key)) case final d?) d,
      ]..sort((a, b) => b.savedAt.compareTo(a.savedAt));
    } catch (_) {
      return const [];
    }
  }

  Future<void> remove(String userId, String draftId) =>
      _removeWhere((key) => key == _key(userId, draftId));

  Future<void> clearAll() => _removeWhere((_) => true);

  Future<void> clearOthers(String userId) =>
      _removeWhere((key) => !key.startsWith(_userPrefix(userId)));

  Future<void> _removeWhere(bool Function(String key) test) async {
    try {
      final prefs = await _prefs();
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(_prefix) && test(key)) await prefs.remove(key);
      }
    } catch (_) {
      // memoria del browser non disponibile: non c'è niente da togliere
    }
  }
}

final draftStoreProvider = Provider<DraftStore>((_) => DraftStore());
