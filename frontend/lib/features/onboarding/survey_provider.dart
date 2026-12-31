import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/draft_store.dart';
import 'package:pre_ape/features/onboarding/energy_options.dart';
import 'package:pre_ape/models/energy.dart';
import 'package:pre_ape/models/survey.dart';
import 'package:pre_ape/services/api_client.dart';

import 'web_geolocation_stub.dart'
    if (dart.library.js_interop) 'web_geolocation.dart';
import 'web_media.dart';

/// Default centre of Italy (near Rome) used when the browser Geolocation
/// API is unavailable or the user denies the permission prompt.
const _defaultLatLng = (lat: 41.9028, lng: 12.4964);

class SurveyData {
  /// Server id once the survey has been saved at least once (null = new).
  String? surveyId;

  /// Practice header: reference/title and client name; free-text notes.
  String? title;
  String? clientName;
  String? notes;

  /// `draft` | `completed` (server status).
  String status = 'draft';

  String? address;

  /// Superficie utile (m²). Default 80 m² – alloggio tipo.
  double squareMeters = 80.0;

  /// Default 2.7 m – standard residential floor-to-ceiling height.
  double avgHeight = 2.7;

  /// Coordinates – initialised to centre of Italy; updated by
  /// browser Geolocation when available.
  double latitude = _defaultLatLng.lat;
  double longitude = _defaultLatLng.lng;

  /// False while the coordinates are still the centre-of-Italy placeholder:
  /// then they are neither sent to the server nor printed in the report.
  bool get hasLocation =>
      latitude != _defaultLatLng.lat || longitude != _defaultLatLng.lng;

  /// True while the browser Geolocation request is in flight.
  bool locating = false;

  /// Input del calcolo energetico (schema `BuildingInputs` del backend,
  /// valori in `energy_options.dart`). Chiave assente = dato non rilevato:
  /// il server usa un valore tipico e lo elenca in `result.assunzioni`.
  Map<String, Object?> building = {};

  /// Ultima stima calcolata dal server (null finché non arriva).
  EnergyResult? result;

  /// True while an estimate request is in flight.
  bool estimating = false;

  /// Photos captured for the survey, keyed by slot label
  /// (e.g. 'Facciata') and valued as a base64 data-URL.
  Map<String, String> photos = {};

  /// Additional photos of the survey, valued as base64 data-URLs.
  /// Order = stable index used by [SurveyNotifier.removeAdditionalPhoto];
  /// capped at [kMaxAdditionalPhotos].
  List<String> additionalPhotos = [];

  /// Dati catastali (unità immobiliari), max [kMaxCadastralUnits].
  List<CadastralUnit> cadastral = [];

  /// Score 0–100 for the gauge (server `punteggio`), null before the first
  /// estimate or while the minimum data are missing.
  double? get score => (result?.hasClass ?? false) ? result!.punteggio : null;

  SurveyData copyWith({
    String? surveyId,
    String? title,
    String? clientName,
    String? notes,
    String? status,
    String? address,
    double? squareMeters,
    double? avgHeight,
    double? latitude,
    double? longitude,
    bool? locating,
    Map<String, Object?>? building,
    EnergyResult? result,
    bool? estimating,
    Map<String, String>? photos,
    List<String>? additionalPhotos,
    List<CadastralUnit>? cadastral,
  }) {
    return SurveyData()
      ..surveyId = surveyId ?? this.surveyId
      ..title = title ?? this.title
      ..clientName = clientName ?? this.clientName
      ..notes = notes ?? this.notes
      ..status = status ?? this.status
      ..address = address ?? this.address
      ..photos = photos ?? this.photos
      ..additionalPhotos = additionalPhotos ?? this.additionalPhotos
      ..cadastral = cadastral ?? this.cadastral
      ..squareMeters = squareMeters ?? this.squareMeters
      ..avgHeight = avgHeight ?? this.avgHeight
      ..latitude = latitude ?? this.latitude
      ..longitude = longitude ?? this.longitude
      ..locating = locating ?? this.locating
      ..building = building ?? this.building
      ..result = result ?? this.result
      ..estimating = estimating ?? this.estimating;
  }
}

/// First-MVP flat columns → `building` keys (old surveys keep their answers).
const _legacyHeating = {
  'Pompa di Calore': 'pompa_calore_aria_acqua',
  'Condensazione': 'caldaia_condensazione',
  'Pellet': 'stufa_pellet',
  'Gas': 'caldaia_tradizionale',
  'Caldaia a Condensazione': 'caldaia_condensazione',
  'Caldaia Tradizionale': 'caldaia_tradizionale',
  'Stufa a Pellet': 'stufa_pellet',
  'Pompa Calore Aria-Aria': 'split_aria_aria',
};

Map<String, Object?> _buildingFrom(SurveyRead s) {
  final b = <String, Object?>{...?s.building};
  void legacy(String key, Object? value, List<Opt> allowed) {
    if (b.containsKey(key) || value == null) return;
    if (allowed.any((o) => o.value == value)) b[key] = value;
  }

  legacy('spessore_muri', s.wallThickness, spessoreOpts);
  legacy('telaio', s.windowFrame, telaioOpts);
  legacy('vetro', s.windowGlass, vetroOpts);
  legacy('generatore',
      _legacyHeating[s.generatorType] ?? _legacyHeating[s.heatingType], generatoreOpts);
  if (!b.containsKey('anno_generatore') && s.generatorYear != null) {
    b['anno_generatore'] = s.generatorYear;
  }
  if (!b.containsKey('potenza_kw') && s.generatorPowerKw != null) {
    b['potenza_kw'] = s.generatorPowerKw;
  }
  return b;
}

class SurveyNotifier extends ChangeNotifier {
  SurveyNotifier({
    ApiClient? api,
    this.estimateDebounce = const Duration(milliseconds: 500),
  }) : _api = api;

  /// Client used for the live estimate (null in unit tests: no estimate).
  final ApiClient? _api;
  final Duration estimateDebounce;

  static const int totalSteps = 6;

  SurveyData _data = SurveyData();
  int _currentStep = 1;
  bool _locationFetched = false;
  bool _saving = false;
  bool _dirty = false;
  // Bumped by every edit: a save only clears [dirty] if nothing changed
  // while its request was in flight.
  int _revision = 0;
  // Bumped when another survey is loaded: an answer that arrives after that
  // belongs to the previous one.
  int _session = 0;
  // `updated_at` of the server version these data come from (null = new).
  String? _version;
  // Photos are megabytes: a PUT carries them only when they changed.
  int _photosRevision = 0;
  int _savedPhotosRevision = 0;
  String _draftId = _newDraftId();
  Future<void>? _inFlight;
  Timer? _estimateTimer;
  int _estimateSeq = 0;
  bool _disposed = false;

  SurveyData get data => _data;
  int get currentStep => _currentStep;

  /// True while a save request is in flight.
  bool get saving => _saving;

  /// True when there are changes not yet saved to the server.
  bool get dirty => _dirty;

  /// Bumped by every edit.
  int get revision => _revision;

  /// Bumped by every photo change.
  int get photosRevision => _photosRevision;

  /// Changes when another survey (or version) is loaded in the wizard.
  int get session => _session;

  /// Key of this survey's local draft, and the id a new survey is created with.
  String get draftId => _draftId;

  /// Random UUID (v4).
  static String _newDraftId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex =
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  void _touch({bool photos = false}) {
    _dirty = true;
    _revision++;
    if (photos) _photosRevision++;
  }

  void _startSession({String? version}) {
    _session++;
    _version = version;
    _savedPhotosRevision = _photosRevision;
    _draftId = _newDraftId();
    _dirty = false;
    // A pending estimate belongs to the previous survey.
    _estimateTimer?.cancel();
    _estimateSeq++;
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _estimateTimer?.cancel();
    super.dispose();
  }

  /// Start a brand-new survey (fresh state, GPS lookup allowed again).
  void startNew() {
    _data = SurveyData();
    _currentStep = 1;
    _locationFetched = false;
    _startSession();
    notifyListeners();
    _scheduleEstimate(immediate: true);
  }

  /// Load a survey fetched from the server into the wizard.
  void loadFrom(SurveyRead s) {
    final data = SurveyData()
      ..surveyId = s.id
      ..title = s.title
      ..clientName = s.clientName
      ..notes = s.notes
      ..status = s.status
      ..address = s.address
      ..squareMeters = s.squareMeters ?? 80.0
      ..avgHeight = s.avgHeight ?? 2.7
      ..latitude = s.latitude ?? _defaultLatLng.lat
      ..longitude = s.longitude ?? _defaultLatLng.lng
      ..building = _buildingFrom(s)
      ..result = s.energyResult
      ..photos = Map<String, String>.of(s.photos ?? const {})
      ..additionalPhotos = List<String>.of(s.additionalPhotos ?? const [])
      ..cadastral = List<CadastralUnit>.of(s.cadastral ?? const []);
    _data = data;
    _currentStep = 1;
    // An existing survey already has its position: never overwrite it via GPS.
    _locationFetched = true;
    _startSession(version: s.version);
    notifyListeners();
    if (!(data.result?.knowsMissing ?? false)) {
      _scheduleEstimate(immediate: true);
    }
  }

  // ── Local draft ──────────────────────────────────────────────────────

  /// The unsaved state, to be kept on this device.
  SurveyDraft toDraft() => SurveyDraft(
        id: _draftId,
        savedAt: DateTime.now(),
        surveyId: _data.surveyId,
        baseVersion: _version,
        step: _currentStep,
        wire: toWire(photos: _sendPhotos).toJson(),
      );

  /// Restore a local draft on top of the server version it started from
  /// ([server] null = survey never saved). With [asCopy] it becomes a new
  /// survey and the stored one stays as it is.
  void loadDraft(SurveyDraft draft, {SurveyRead? server, bool asCopy = false}) {
    if (server == null) {
      startNew();
    } else {
      loadFrom(server);
    }
    final w = SurveyCreate.fromJson(draft.wire);
    _data = _data.copyWith(
      title: w.title,
      clientName: w.clientName,
      notes: w.notes,
      address: w.address,
      latitude: w.latitude,
      longitude: w.longitude,
      squareMeters: w.squareMeters,
      avgHeight: w.avgHeight,
      building: {...?w.building},
      photos: w.photos == null ? null : {...w.photos!},
      additionalPhotos:
          w.additionalPhotos == null ? null : [...w.additionalPhotos!],
      cadastral: w.cadastral == null ? null : [...w.cadastral!],
    );
    _draftId = draft.id;
    _currentStep = draft.step.clamp(1, totalSteps);
    _locationFetched = true;
    _touch(photos: draft.hasPhotos);
    if (asCopy) {
      _detach();
    }
    notifyListeners();
    _scheduleEstimate(immediate: true);
  }

  /// True when [draft] holds nothing that [server] does not already have (its
  /// save got through, but the page closed before knowing it).
  static bool draftIsStored(SurveyDraft draft, SurveyRead server) {
    final stored = (SurveyNotifier()..loadFrom(server)).toWire().toJson();
    Object? norm(Object? v) => switch (v) {
          num n => n.toDouble(),
          Map m => {
              for (final k in m.keys.map((k) => '$k').toList()..sort())
                k: norm(m[k]),
            },
          List l => l.map(norm).toList(),
          _ => v,
        };
    return !draft.photosMissing &&
        draft.wire.entries.every((e) =>
            jsonEncode(norm(e.value)) == jsonEncode(norm(stored[e.key])));
  }

  /// Keep the current data as a new survey: the one on the server, changed
  /// elsewhere in the meantime, is not touched.
  void continueAsCopy() {
    _detach();
    _session++; // the text fields must show the new title
    notifyListeners();
  }

  void _detach() {
    final title = (_data.title?.trim().isNotEmpty ?? false)
        ? _data.title!.trim()
        : 'Sopralluogo';
    _data = _data.copyWith(title: '$title (copia)')..surveyId = null;
    _version = null;
    _draftId = _newDraftId();
    _touch(photos: true);
  }

  bool get _sendPhotos =>
      _data.surveyId == null || _photosRevision != _savedPhotosRevision;

  /// Energy-relevant subset of the survey (body of `POST /estimate`).
  Map<String, Object?> estimateBody() => <String, Object?>{
        'square_meters': _data.squareMeters,
        'avg_height': _data.avgHeight,
        if (_data.address != null && _data.address!.isNotEmpty)
          'address': _data.address,
        if (_data.hasLocation) 'latitude': _data.latitude,
        if (_data.hasLocation) 'longitude': _data.longitude,
        'building': <String, Object?>{
          for (final e in _data.building.entries)
            if (e.value != null) e.key: e.value,
        },
      };

  /// Wire DTO for POST/PUT. Without [photos] the server keeps the stored ones.
  SurveyCreate toWire(
      {String? id,
      String? status,
      bool photos = true,
      String? baseUpdatedAt}) {
    return SurveyCreate(
      id: id,
      title: _data.title,
      clientName: _data.clientName,
      notes: _data.notes,
      status: status,
      address: _data.address,
      latitude: _data.hasLocation ? _data.latitude : null,
      longitude: _data.hasLocation ? _data.longitude : null,
      squareMeters: _data.squareMeters,
      avgHeight: _data.avgHeight,
      building: Map<String, Object?>.of(_data.building),
      photos: photos ? _data.photos : null,
      additionalPhotos: photos ? _data.additionalPhotos : null,
      baseUpdatedAt: baseUpdatedAt,
      // Le unità lasciate vuote non vanno sul server.
      cadastral: [
        for (final u in _data.cadastral)
          if (!u.isEmpty) u,
      ],
    );
  }

  /// Save to the server (create the first time, then update).
  ///
  /// [complete] marks the survey as `completed`; [auto] is the background
  /// save, which does not lock the buttons ([saving] stays false). One request
  /// at a time: a save asked while another is in flight runs after it, and
  /// only if something is left to save. Throws [ApiException] on failure
  /// (state untouched, still dirty), with status 409 when the server has a
  /// newer version.
  Future<void> save(ApiClient api,
      {bool complete = false, bool auto = false}) async {
    final session = _session;
    if (!auto) {
      if (_saving) return;
      _saving = true;
      notifyListeners();
    }
    try {
      if (_inFlight != null) {
        while (_inFlight != null) {
          await _inFlight;
        }
        if (session != _session || (!_dirty && !complete)) return;
      }
      final done = Completer<void>();
      _inFlight = done.future;
      try {
        await _send(api, session, complete);
      } finally {
        _inFlight = null;
        done.complete();
      }
    } finally {
      if (!auto) _saving = false;
      notifyListeners();
    }
  }

  Future<void> _send(ApiClient api, int session, bool complete) async {
    final revision = _revision;
    final photosRevision = _photosRevision;
    final status = complete ? 'completed' : null;
    final SurveyRead saved;
    if (_data.surveyId == null) {
      final id = _draftId;
      try {
        saved = await api.createSurvey(toWire(id: id, status: status));
      } on ApiException catch (e) {
        if (e.statusCode != 409 || session != _session) rethrow;
        // An earlier create got through but its answer was lost.
        final stored = await api.getSurvey(id);
        if (session != _session) return;
        _data = _data.copyWith(surveyId: id);
        if (stored.updatedAt != stored.createdAt) rethrow; // changed elsewhere
        _version = stored.version;
        return _send(api, session, complete);
      }
    } else {
      saved = await api.updateSurvey(
        _data.surveyId!,
        toWire(
            status: status, photos: _sendPhotos, baseUpdatedAt: _version),
      );
    }
    if (session != _session) return; // another survey is open now
    // Edits made during the request are not on the server yet: keep them
    // dirty (and keep the live estimate, which already reflects them).
    final unchanged = revision == _revision;
    _version = saved.version;
    _savedPhotosRevision = photosRevision;
    _data = _data.copyWith(
      surveyId: saved.id,
      status: saved.status,
      result: unchanged ? saved.energyResult : null,
    );
    if (unchanged) _dirty = false;
  }

  // ── Live estimate ────────────────────────────────────────────────────

  void _scheduleEstimate({bool immediate = false}) {
    if (_api == null) return;
    _estimateTimer?.cancel();
    _estimateTimer = Timer(
      immediate ? Duration.zero : estimateDebounce,
      refreshEstimate,
    );
  }

  /// Ask the server for a fresh estimate now. Errors keep the previous
  /// result (a failed preview must never block the survey).
  Future<void> refreshEstimate() async {
    final api = _api;
    if (api == null || !api.isAuthenticated) return;
    final seq = ++_estimateSeq;
    _data = _data.copyWith(estimating: true);
    notifyListeners();
    try {
      final result = await api.estimate(estimateBody());
      if (seq != _estimateSeq || _disposed) return;
      _data = _data.copyWith(result: result, estimating: false);
    } on ApiException {
      if (seq != _estimateSeq || _disposed) return;
      _data = _data.copyWith(estimating: false);
    }
    notifyListeners();
  }

  // ── Field updates ────────────────────────────────────────────────────

  void updateTitle(String value) {
    _data = _data.copyWith(title: value);
    _touch();
    notifyListeners();
  }

  void updateClientName(String value) {
    _data = _data.copyWith(clientName: value);
    _touch();
    notifyListeners();
  }

  void updateNotes(String value) {
    _data = _data.copyWith(notes: value);
    _touch();
    notifyListeners();
  }

  void updateAddress(String address) {
    _data = _data.copyWith(address: address);
    _touch();
    notifyListeners();
    _scheduleEstimate();
  }

  void updateSquareMeters(double mq) {
    _data = _data.copyWith(squareMeters: mq);
    _touch();
    notifyListeners();
    _scheduleEstimate();
  }

  void updateAvgHeight(double height) {
    _data = _data.copyWith(avgHeight: height);
    _touch();
    notifyListeners();
    _scheduleEstimate();
  }

  void updateLatLng(double lat, double lng) {
    _data = _data.copyWith(latitude: lat, longitude: lng);
    _touch();
    notifyListeners();
    _scheduleEstimate();
  }

  /// Value of a `building` input (null = not surveyed).
  Object? building(String key) => _data.building[key];

  /// Set (or clear, with null) a `building` input and refresh the estimate.
  void setBuilding(String key, Object? value) {
    final updated = Map<String, Object?>.of(_data.building);
    if (value == null) {
      updated.remove(key);
    } else {
      updated[key] = value;
    }
    _data = _data.copyWith(building: updated);
    _touch();
    notifyListeners();
    _scheduleEstimate();
  }

  /// Set several `building` inputs at once (e.g. comune + provincia).
  void setBuildingAll(Map<String, Object?> values) {
    final updated = Map<String, Object?>.of(_data.building);
    values.forEach((k, v) => v == null ? updated.remove(k) : updated[k] = v);
    _data = _data.copyWith(building: updated);
    _touch();
    notifyListeners();
    _scheduleEstimate();
  }

  /// Attach (or replace) the photo for a slot label.
  ///
  /// Returns false (state untouched) when [dataUrl] is not an
  /// `data:image/*;base64,` URL, exceeds the per-photo cap
  /// [kMaxPhotoBytes] or would push the whole photo state over
  /// [kMaxTotalPhotoBytes].
  bool updatePhoto(String slot, String dataUrl) {
    if (!isImageDataUrl(dataUrl)) return false;
    final bytes = dataUrlBytes(dataUrl);
    if (bytes > kMaxPhotoBytes) return false;
    final previous = _data.photos[slot];
    final freed = previous == null ? 0 : dataUrlBytes(previous);
    if (!_withinPhotoBudget(bytes, freedBytes: freed)) return false;
    _data = _data.copyWith(photos: {..._data.photos, slot: dataUrl});
    _touch(photos: true);
    notifyListeners();
    return true;
  }

  /// Add an additional photo (M4), at the end of the list.
  ///
  /// Returns false (state untouched) when the cap [kMaxAdditionalPhotos] is
  /// reached or the payload fails validation (image prefix, per-photo cap,
  /// total state cap).
  bool addAdditionalPhoto(String dataUrl) {
    if (_data.additionalPhotos.length >= kMaxAdditionalPhotos) return false;
    if (!isImageDataUrl(dataUrl)) return false;
    final bytes = dataUrlBytes(dataUrl);
    if (bytes > kMaxPhotoBytes) return false;
    if (!_withinPhotoBudget(bytes)) return false;
    _data = _data.copyWith(
      additionalPhotos: [..._data.additionalPhotos, dataUrl],
    );
    _touch(photos: true);
    notifyListeners();
    return true;
  }

  /// Remove the additional photo at [index] (stable index: remaining photos
  /// keep their relative order).  Returns false when the index is out of
  /// range.
  bool removeAdditionalPhoto(int index) {
    if (index < 0 || index >= _data.additionalPhotos.length) return false;
    final updated = [..._data.additionalPhotos]..removeAt(index);
    _data = _data.copyWith(additionalPhotos: updated);
    _touch(photos: true);
    notifyListeners();
    return true;
  }

  /// Total decoded bytes currently held by slot + additional photos.
  int _photoBytesUsed() {
    var total = 0;
    for (final photo in _data.photos.values) {
      total += dataUrlBytes(photo);
    }
    for (final photo in _data.additionalPhotos) {
      total += dataUrlBytes(photo);
    }
    return total;
  }

  /// True when storing [incomingBytes] (after freeing [freedBytes]) stays
  /// within [kMaxTotalPhotoBytes].
  bool _withinPhotoBudget(int incomingBytes, {int freedBytes = 0}) =>
      _photoBytesUsed() - freedBytes + incomingBytes <= kMaxTotalPhotoBytes;

  /// Remove the photo stored for a slot label, if any.
  void removePhoto(String slot) {
    if (!_data.photos.containsKey(slot)) return;
    final updated = {..._data.photos}..remove(slot);
    _data = _data.copyWith(photos: updated);
    _touch(photos: true);
    notifyListeners();
  }

  // ── Dati catastali ───────────────────────────────────────────────────

  /// Add an empty cadastral unit. False when [kMaxCadastralUnits] is reached.
  bool addCadastralUnit([CadastralUnit unit = const CadastralUnit()]) {
    if (_data.cadastral.length >= kMaxCadastralUnits) return false;
    _data = _data.copyWith(cadastral: [..._data.cadastral, unit]);
    _touch();
    notifyListeners();
    return true;
  }

  /// Replace the unit at [index]. False when the index is out of range.
  bool updateCadastralUnit(int index, CadastralUnit unit) {
    if (index < 0 || index >= _data.cadastral.length) return false;
    final updated = [..._data.cadastral]..[index] = unit;
    _data = _data.copyWith(cadastral: updated);
    _touch();
    notifyListeners();
    return true;
  }

  /// Set one field of the unit at [index] (null/empty clears it).
  void setCadastralField(int index, String key, Object? value) {
    if (index < 0 || index >= _data.cadastral.length) return;
    updateCadastralUnit(index, _data.cadastral[index].withField(key, value));
  }

  /// Remove the unit at [index]. False when the index is out of range.
  bool removeCadastralUnit(int index) {
    if (index < 0 || index >= _data.cadastral.length) return false;
    final updated = [..._data.cadastral]..removeAt(index);
    _data = _data.copyWith(cadastral: updated);
    _touch();
    notifyListeners();
    return true;
  }

  /// Apply the units proposed by a visura: empty units are dropped, a unit
  /// with the same foglio/particella/sub is completed with the visura values
  /// (which win where present), the others are appended (up to the cap).
  void applyCadastralProposal(List<CadastralUnit> proposed) {
    final units = [
      for (final u in _data.cadastral)
        if (!u.isEmpty) u,
    ];
    for (final p in proposed) {
      if (p.isEmpty) continue;
      final i = units.indexWhere((u) => u.sameParcelAs(p));
      if (i >= 0) {
        units[i] = units[i].mergedWith(p);
      } else if (units.length < kMaxCadastralUnits) {
        units.add(p);
      }
    }
    _data = _data.copyWith(cadastral: units);
    _touch();
    notifyListeners();
  }

  void nextStep() {
    if (_currentStep < totalSteps) {
      _currentStep++;
      notifyListeners();
    }
  }

  void previousStep() {
    if (_currentStep > 1) {
      _currentStep--;
      notifyListeners();
    }
  }

  /// Jump to a step (step indicator, "completa i dati" links).
  void goToStep(int step) {
    if (step < 1 || step > totalSteps || step == _currentStep) return;
    _currentStep = step;
    notifyListeners();
  }

  /// Attempt to fetch the user's coordinates via the browser Geolocation API
  /// and reverse-geocode them through Nominatim.  On failure, silently keeps
  /// the Italy default so the survey can proceed without blocking the user.
  ///
  /// Safe to call multiple times; only the first invocation triggers the flow
  /// unless [force] is true (explicit "Usa la mia posizione" button press).
  Future<void> fetchLocation({bool force = false}) async {
    if (_locationFetched && !force) return;
    _locationFetched = true;
    if (!kIsWeb) return;

    _data = _data.copyWith(locating: true);
    notifyListeners();

    try {
      final pos = await fetchBrowserGeolocation(
        timeout: const Duration(seconds: 8),
      );
      _data = _data.copyWith(
        latitude: pos.lat,
        longitude: pos.lng,
      );
      // An explicit "Usa la mia posizione" changes a saved survey: mark it
      // unsaved, or the exit prompt and the CENED export would miss it.
      if (force) _touch();
      notifyListeners();
      _scheduleEstimate();

      // Best-effort reverse geocoding – non-blocking failure.
      final addr = await reverseGeocode(pos.lat, pos.lng);
      if (addr != null && addr.isNotEmpty) {
        _data = _data.copyWith(address: addr);
        notifyListeners();
        _scheduleEstimate();
      }
    } catch (_) {
      // Permission denied or timeout – keep Italy default.
    } finally {
      _data = _data.copyWith(locating: false);
      notifyListeners();
    }
  }
}

final surveyProvider = ChangeNotifierProvider<SurveyNotifier>((ref) {
  return SurveyNotifier(api: ref.watch(apiClientProvider));
});
