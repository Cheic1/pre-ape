/// Salvataggio automatico del wizard, in due tempi:
///
/// 1. subito, una bozza su questo dispositivo ([DraftStore]);
/// 2. dopo una breve pausa, il salvataggio sul server. Quando riesce la bozza
///    locale si cancella.
///
/// Il server rifiuta (409) un salvataggio partito da una versione vecchia:
/// qui ci si ferma e decide il tecnico, senza sovrascrivere niente.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pre_ape/features/onboarding/draft_store.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/services/api_client.dart';

enum AutosaveStatus {
  idle(''),
  pending('Modifiche da salvare…'),
  saving('Salvataggio…'),
  saved('Salvato'),
  offline('Senza rete: modifiche tenute su questo dispositivo'),
  expired('Sessione scaduta: premi Salva per rientrare'),
  failed('Non salvato: premi Salva per vedere il motivo'),
  conflict('Modificata altrove: premi Salva per scegliere');

  const AutosaveStatus(this.label);

  final String label;
}

class SurveyAutosave extends ChangeNotifier {
  SurveyAutosave({
    required this.survey,
    required this.api,
    required this.store,
    required this.userId,
    this.onConflict,
    this.draftDelay = const Duration(milliseconds: 300),
    this.saveDelay = const Duration(seconds: 3),
    this.maxDelay = const Duration(seconds: 15),
    this.retryDelay = const Duration(seconds: 20),
  })  : _revision = survey.revision,
        _draftId = survey.draftId {
    survey.addListener(_onSurveyChange);
    // Una bozza ripresa è già da salvare all'apertura.
    if (survey.dirty) _edited();
  }

  final SurveyNotifier survey;
  final ApiClient api;
  final DraftStore store;
  final String userId;

  /// La pratica è cambiata sul server: chiedere al tecnico cosa fare.
  final VoidCallback? onConflict;

  final Duration draftDelay;
  final Duration saveDelay;

  /// Chi scrive senza fermarsi salva comunque ogni tanto.
  final Duration maxDelay;
  final Duration retryDelay;

  int _revision;
  String _draftId; // della pratica seguita: scartandola, quello di survey cambia
  bool _unsaved = false;
  bool _stopped = false;
  Timer? _draftTimer;
  Timer? _saveTimer;
  Timer? _maxTimer;
  // Le foto che non entrano nella memoria del browser non si riprovano a ogni
  // tasto, solo quando cambiano.
  int? _photosTooBig;
  AutosaveStatus _status = AutosaveStatus.idle;

  AutosaveStatus get status => _status;

  void _set(AutosaveStatus value) {
    if (_stopped || _status == value) return;
    _status = value;
    notifyListeners();
  }

  void _onSurveyChange() {
    if (_stopped) return;
    if (!survey.dirty) {
      if (_unsaved) _settled();
    } else if (survey.revision != _revision) {
      _edited();
    }
  }

  void _edited() {
    _revision = survey.revision;
    if (_draftId != survey.draftId) {
      // Diventata una copia: prima la bozza nuova, poi via la vecchia.
      final old = _draftId;
      _draftId = survey.draftId;
      unawaited(writeDraft().then((_) => store.remove(userId, old)));
    }
    _unsaved = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(draftDelay, writeDraft);
    if (_status == AutosaveStatus.conflict) return; // aspetta la scelta
    if (_status != AutosaveStatus.saving) _set(AutosaveStatus.pending);
    _scheduleSave(saveDelay);
    if (!(_maxTimer?.isActive ?? false)) _maxTimer = Timer(maxDelay, saveNow);
  }

  /// Tutto sul server (o scartato): la bozza locale non serve più.
  void _settled() {
    _unsaved = false;
    _cancelTimers();
    unawaited(store.remove(userId, _draftId));
    _set(AutosaveStatus.saved);
  }

  void _cancelTimers() {
    _draftTimer?.cancel();
    _saveTimer?.cancel();
    _maxTimer?.cancel();
  }

  void _scheduleSave(Duration delay) {
    _saveTimer?.cancel();
    _saveTimer = Timer(delay, saveNow);
  }

  /// Scrive subito la bozza su questo dispositivo. False se non c'è riuscito
  /// o se ha dovuto lasciare fuori le foto nuove.
  Future<bool> writeDraft() async {
    _draftTimer?.cancel();
    if (_stopped || !survey.dirty) return true;
    final draft = survey.toDraft();
    final photos = survey.photosRevision;
    if (!draft.hasPhotos) return store.write(userId, draft);
    if (_photosTooBig != photos) {
      if (await store.write(userId, draft)) return true;
      _photosTooBig = photos;
      // Salvato (o abbandonato) nel frattempo: niente bozza da rifare.
      if (_stopped || !survey.dirty) return true;
    }
    await store.write(userId, draft.withoutPhotos());
    return false;
  }

  /// Salva ora sul server, se c'è qualcosa da salvare.
  Future<void> saveNow() async {
    _saveTimer?.cancel();
    _maxTimer?.cancel();
    if (_stopped || !survey.dirty) return;
    if (survey.saving) return _scheduleSave(saveDelay); // "Salva" in corso
    if (_status == AutosaveStatus.saving || _status == AutosaveStatus.conflict) {
      return;
    }
    _set(AutosaveStatus.saving);
    final revision = survey.revision;
    try {
      await survey.save(api, auto: true);
      if (_stopped || !survey.dirty) return; // _settled ha già fatto il resto
      // Modifiche arrivate durante il salvataggio.
      _set(AutosaveStatus.pending);
      _scheduleSave(saveDelay);
    } on UnauthorizedException {
      _set(AutosaveStatus.expired);
    } on ApiException catch (e) {
      if (_stopped) return;
      if (e.statusCode == 409) {
        _set(AutosaveStatus.conflict);
        onConflict?.call();
      } else if (e.statusCode == 0 || e.statusCode >= 500) {
        _set(AutosaveStatus.offline);
        _scheduleSave(retryDelay);
      } else {
        _set(AutosaveStatus.failed);
        // Dato rifiutato: si riprova solo se nel frattempo è cambiato.
        if (survey.revision != revision) _scheduleSave(saveDelay);
      }
    }
  }

  /// Dopo la scelta su un conflitto: riparte con le prossime modifiche.
  void resume() {
    if (_status != AutosaveStatus.conflict || _stopped) return;
    _status = AutosaveStatus.idle;
    if (survey.dirty) {
      _edited();
    } else {
      notifyListeners();
    }
  }

  /// Smette di seguire la pratica, senza toccare la bozza locale.
  void stop() {
    if (_stopped) return;
    _stopped = true;
    _cancelTimers();
    survey.removeListener(_onSurveyChange);
  }

  @override
  void dispose() {
    // Pagina chiusa con modifiche in sospeso (es. sessione scaduta).
    if (!_stopped && survey.dirty) unawaited(writeDraft());
    stop();
    super.dispose();
  }
}
