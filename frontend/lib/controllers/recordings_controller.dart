// Koordiniert Aufnahmenliste, Upload, Löschung und Analyseaktionen für die
// Datenansicht.

import 'package:flutter/foundation.dart';

import '../models/recording.dart';
import '../models/analysis_results.dart';
import '../services/recordings_api.dart';
import '../services/analysis_api.dart';
import '../services/api_request.dart';
import '../services/audio_file_picker.dart';
import 'analysis_observer.dart';

/// Beschreibt den Stand des aktuellen Listenabrufs für die Datenansicht.
enum RecordingsLoadStatus { idle, loading, ready, failed }

/// Ein Abrufresultat mit interner Herkunfts- und Reihenfolgekennung.
/// Vor weiteren Aktionen nach einem await nochmals isCurrent prüfen.
class RecordingsLoadResult {
  final Object _owner;
  final int _version;
  final List<Recording>? recordings;
  final Object? error;

  /// Verknüpft das Ergebnis eines Listenabrufs mit seinem Controller und seiner Abrufnummer.
  const RecordingsLoadResult._({
    required Object owner,
    required int version,
    this.recordings,
    this.error,
  }) : _owner = owner,
       _version = version;
}

/// Entscheidung nach einem Upload; die View führt die UI-Aktionen aus.
class RecordingUploadOutcome {
  final bool shouldReload;
  final String? message;
  final ({String recordingId, String analysisAttemptId})? analysisToObserve;

  /// Bündelt nach dem Upload Meldung, Nachladebedarf und eine eventuell zu beobachtende
  /// Analyse.
  const RecordingUploadOutcome._({
    required this.shouldReload,
    this.message,
    this.analysisToObserve,
  });
}

/// Bestätigter Startauftrag oder Rückmeldung für die Oberfläche.
class AnalysisStartOutcome {
  final String message;
  final bool shouldReload;
  final ({String recordingId, String? analysisAttemptId, bool reanalyze})?
  analysisToObserve;

  /// Hält fest, was die View nach einem Startversuch anzeigen oder aktualisieren soll.
  const AnalysisStartOutcome._({
    required this.message,
    this.shouldReload = false,
    this.analysisToObserve,
  });
}

/// Die Oberfläche stellt die Löschfrage und liefert die Benutzerentscheidung.
typedef ConfirmRecordingDeletion = Future<bool?> Function(Recording recording);

/// Teilt der View nach einem Löschversuch die Meldung und den Bedarf zum
/// Nachladen mit.
class RecordingDeleteOutcome {
  final String message;
  final bool shouldReload;

  /// Gibt der View die Löschmeldung und die Entscheidung zum Nachladen der Liste mit.
  const RecordingDeleteOutcome._({
    required this.message,
    required this.shouldReload,
  });
}

/// Ergebnisabruf mit interner Herkunfts- und Aktionskennung für die Oberfläche.
class AnalysisResultsOutcome {
  final Object _owner;
  final String _recordingId;
  final int _actionVersion;
  final AnalysisResults? results;
  final String? message;

  /// Ordnet Treffer oder Fehlermeldung dem Ergebnisabruf einer bestimmten Aufnahme zu.
  const AnalysisResultsOutcome._({
    required Object owner,
    required String recordingId,
    required int actionVersion,
    this.results,
    this.message,
  }) : _owner = owner,
       _recordingId = recordingId,
       _actionVersion = actionVersion;
}

/// Verwaltet die Aufnahmenliste und Datenaktionen für die View.
class RecordingsController extends ChangeNotifier {
  final RecordingsApi _api;
  final AnalysisApi? _analysisApi;
  RecordingsLoadStatus _status = RecordingsLoadStatus.idle;
  List<Recording> _recordings = const [];
  Object? _error;
  // Mehrere Listenabrufe können gleichzeitig ausstehen. An der laufenden Nummer
  // erkennt load, welche Antwort die sichtbare Liste noch aktualisieren darf.
  int _loadVersion = 0;
  bool _disposed = false;
  bool _isUploading = false;
  final Set<String> _deletedIds = {};
  final Set<String> _startingAnalysisIds = {};
  final Set<String> _deletingRecordingIds = {};
  final Map<String, int> _resultActionVersions = {};
  late final AnalysisObserver _analysisObserver = AnalysisObserver(
    pollRecordings: _pollAnalysisStatuses,
  );
  String? _pollingErrorMessage;

  /// Übernimmt die API-Dienste für Aufnahmedaten und Analysen.
  RecordingsController({required RecordingsApi api, AnalysisApi? analysisApi})
    : _api = api,
      _analysisApi = analysisApi;

  /// Meldet, ob für diese Aufnahme noch eine Startanfrage aussteht.
  bool isStartingAnalysis(String recordingId) =>
      _startingAnalysisIds.contains(recordingId);

  /// Fordert die Analyse dieser Aufnahme an und beobachtet den angenommenen Versuch.
  /// Vor Freigabe der HTTP-Sperre wird ein angenommener Versuch registriert.
  /// Die längere Pending-Sperre endet erst mit dem beobachteten Abschluss.
  Future<AnalysisStartOutcome?> startAnalysis(
    String recordingId, {
    bool reanalyze = false,
  }) async {
    final analysisApi = _analysisApi;
    if (_disposed ||
        analysisApi == null ||
        isDeleted(recordingId) ||
        recordingById(recordingId)?.status == RecordingStatus.done ||
        isStartingAnalysis(recordingId) ||
        isAnalysisPending(recordingId) ||
        isDeleting(recordingId)) {
      return null;
    }

    // Schon vor dem ersten await erfahren die Listener vom Start. Dadurch kann die
    // View den Startknopf sperren, während der HTTP-Aufruf noch unterwegs ist.
    _startingAnalysisIds.add(recordingId);
    notifyListeners();
    try {
      final attemptId = await analysisApi.startAnalysis(
        recordingId,
        reanalyze: reanalyze,
      );
      if (_disposed || isDeleted(recordingId)) return null;

      // Ältere 202-Antworten ohne Kennung werden weiterhin beobachtet.
      _observeAnalysis(
        recordingId,
        reanalyze: reanalyze,
        analysisAttemptId: attemptId,
      );
      return AnalysisStartOutcome._(
        message: 'Analyse eingereiht',
        analysisToObserve: (
          recordingId: recordingId,
          analysisAttemptId: attemptId,
          reanalyze: reanalyze,
        ),
      );
    } catch (error) {
      if (_disposed || isDeleted(recordingId)) return null;

      if (error is ApiTimeoutException) {
        // Die View liest nach; kein automatischer zweiter POST.
        return AnalysisStartOutcome._(
          message: error.message,
          shouldReload: true,
        );
      }
      return AnalysisStartOutcome._(
        message: error is AnalysisApiException
            ? error.message
            : 'Verbindung zum Backend fehlgeschlagen',
      );
    } finally {
      _startingAnalysisIds.remove(recordingId);
      if (!_disposed) notifyListeners();
    }
  }

  /// Meldet, ob gerade eine Datei ausgewählt oder hochgeladen wird.
  bool get isUploading => _isUploading;

  /// Führt Auswahl und Upload aus und registriert bestätigte Analyseaufträge.
  /// Die View übernimmt anschließend Listenreload und Meldung.
  Future<RecordingUploadOutcome?> upload({PickAudioFile? pickAudioFile}) async {
    if (_disposed || _isUploading || pickAudioFile == null) return null;

    // Bereits vor der Auswahl sperren, auch gegen gespeicherte alte Callbacks.
    _isUploading = true;
    notifyListeners();
    var postStarted = false;

    try {
      final selectedFile = await pickAudioFile();
      // Während des nativen Dateidialogs kann die View geschlossen worden sein.
      if (_disposed || selectedFile == null) return null;

      postStarted = true;
      final uploaded = await _api.uploadRecording(
        filename: selectedFile.filename,
        bytes: selectedFile.bytes,
      );
      if (_disposed) return null;

      final attemptId = uploaded.analysisAttemptId;
      final analysisToObserve =
          uploaded.analysisStatus == UploadAnalysisStatus.queued &&
              attemptId != null &&
              attemptId.isNotEmpty
          ? (recordingId: uploaded.id, analysisAttemptId: attemptId)
          : null;

      if (analysisToObserve != null) {
        _observeAnalysis(
          analysisToObserve.recordingId,
          analysisAttemptId: analysisToObserve.analysisAttemptId,
        );
      }
      return RecordingUploadOutcome._(
        shouldReload: true,
        analysisToObserve: analysisToObserve,
        message: uploaded.analysisStatus == UploadAnalysisStatus.notQueued
            ? 'Aufnahme gespeichert. Die Analyse konnte nicht '
                  'eingereiht werden. Bitte später erneut starten.'
            : null,
      );
    } catch (error) {
      if (_disposed) return null;

      // Bei einem Upload-Timeout den Serverstand nachlesen lassen.
      // Ein Fehler des Pickers bedeutet noch keinen gesendeten Auftrag.
      if (postStarted && error is ApiTimeoutException) {
        return RecordingUploadOutcome._(
          shouldReload: true,
          message: error.message,
        );
      }
      return RecordingUploadOutcome._(
        shouldReload: false,
        message: error is RecordingTooLargeException
            ? 'Die Datei ist zu groß (maximal 50 MiB).'
            : 'Upload fehlgeschlagen.',
      );
    } finally {
      _isUploading = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Prüft, ob ein Ergebnisabruf für eine noch vorhandene Aufnahme weiterhin gültig ist.
  bool _isResultsVersionCurrent(String recordingId, int version) =>
      !_disposed &&
      !isDeleting(recordingId) &&
      !isDeleted(recordingId) &&
      (_resultActionVersions[recordingId] ?? 0) == version;

  /// Prüft vor dem Öffnen des Dialogs, ob die Treffer noch zur gültigen Anfrage gehören.
  bool isCurrentResults(AnalysisResultsOutcome outcome) =>
      identical(outcome._owner, this) &&
      _isResultsVersionCurrent(outcome._recordingId, outcome._actionVersion);

  /// Fordert die Treffer einer Aufnahme an und bereitet Ergebnis oder Meldung für den Dialog
  /// vor.
  Future<AnalysisResultsOutcome?> loadResults(String recordingId) async {
    final analysisApi = _analysisApi;
    if (analysisApi == null ||
        _disposed ||
        isDeleting(recordingId) ||
        isDeleted(recordingId)) {
      return null;
    }
    // Die Version gehört zur Aufnahme. Beginnt während des Abrufs eine Löschung,
    // kann die spätere Antwort keinen veralteten Ergebnisdialog mehr öffnen.
    final actionVersion = _resultActionVersions[recordingId] ?? 0;
    try {
      final results = await analysisApi.getDetections(recordingId);
      if (!_isResultsVersionCurrent(recordingId, actionVersion)) return null;
      return AnalysisResultsOutcome._(
        owner: this,
        recordingId: recordingId,
        actionVersion: actionVersion,
        results: results,
      );
    } catch (error) {
      if (!_isResultsVersionCurrent(recordingId, actionVersion)) return null;
      final String message;
      if (error is ApiTimeoutException) {
        message = error.message;
      } else if (error is AnalysisApiException &&
          error.statusCode == 409 &&
          error.code == 'invalid_stored_detection') {
        final filename = recordingById(recordingId)?.filename;
        final label = filename == null || filename.trim().isEmpty
            ? recordingId
            : filename;
        message =
            'Die Analyseergebnisse für „$label“ können nicht angezeigt werden. '
            'Bei mindestens einem gespeicherten Treffer fehlt der Artname.';
      } else if (error is AnalysisApiException) {
        message = error.message;
      } else {
        message = 'Analyseergebnisse konnten nicht angezeigt werden';
      }
      return AnalysisResultsOutcome._(
        owner: this,
        recordingId: recordingId,
        actionVersion: actionVersion,
        message: message,
      );
    }
  }

  /// Meldet, ob für die Aufnahme gerade die Löschbestätigung oder der Löschaufruf aussteht.
  bool isDeleting(String recordingId) =>
      _deletingRecordingIds.contains(recordingId);

  /// Erkennt eine aktive Analyse anhand des Aufnahmezustands und der bekannten Versuchsdaten.
  bool _hasActiveAnalysis(Recording recording) {
    final attemptId = recording.currentAnalysisAttemptId;
    return recording.isAnalysisPending ||
        (attemptId != null && attemptId.isNotEmpty) ||
        isStartingAnalysis(recording.id) ||
        isAnalysisPending(recording.id);
  }

  /// Prüft Status, Analyseaktivität und Löschvermerk der Aufnahme. Der Controller kann den
  /// Zustand nach der Rückfrage erneut prüfen, während die Löschaktion noch gesperrt ist.
  bool _hasDeletableState(Recording recording) {
    final knownRemovableStatus =
        recording.status == RecordingStatus.uploaded ||
        recording.isAnalysisFinished;
    return knownRemovableStatus &&
        !_hasActiveAnalysis(recording) &&
        !isDeleted(recording.id);
  }

  /// Entscheidet, ob die Oberfläche für diese Aufnahme eine Löschung anbieten darf.
  bool canDeleteRecording(Recording recording) {
    if (_disposed || isDeleting(recording.id) || isDeleted(recording.id)) {
      return false;
    }
    return _hasDeletableState(recordingById(recording.id) ?? recording);
  }

  /// Die View stellt nur die Bestätigungsfrage. Die Sperre umfasst sowohl
  /// diese Rückfrage als auch den anschließend bestätigten API-Aufruf.
  Future<RecordingDeleteOutcome?> deleteRecording(
    Recording recording, {
    required ConfirmRecordingDeletion confirm,
  }) async {
    if (!canDeleteRecording(recording)) return null;
    final recordingId = recording.id;
    final beforeConfirmation = recordingById(recordingId) ?? recording;
    _deletingRecordingIds.add(recordingId);
    // Auch nach Abbrechen bleiben zuvor begonnene Ergebnisabrufe entwertet.
    _resultActionVersions[recordingId] =
        (_resultActionVersions[recordingId] ?? 0) + 1;
    notifyListeners();
    var requestSent = false;

    try {
      final confirmed = await confirm(beforeConfirmation);
      if (_disposed || confirmed != true || isDeleted(recordingId)) return null;

      // Während des Dialogs kann ein neuer Serverstand eingetroffen sein.
      final currentRecording = recordingById(recordingId) ?? recording;
      if (!_hasDeletableState(currentRecording)) {
        return const RecordingDeleteOutcome._(
          message:
              'Die Aufnahme hat einen laufenden oder wartenden Analyseauftrag '
              'und kann gerade nicht gelöscht werden.',
          shouldReload: false,
        );
      }

      // Erst der bestätigte API-Aufruf entwertet zuvor begonnene GETs.
      invalidateLoads();
      requestSent = true;
      await _api.deleteRecording(recordingId);
      if (_disposed) return null;

      markDeleted(recordingId);
      return const RecordingDeleteOutcome._(
        message: 'Aufnahme gelöscht.',
        shouldReload: true,
      );
    } catch (error) {
      if (_disposed) return null;
      if (!requestSent) {
        return const RecordingDeleteOutcome._(
          message: 'Die Löschbestätigung konnte nicht abgeschlossen werden.',
          shouldReload: false,
        );
      }
      final String message;
      if (error is ApiTimeoutException) {
        message = error.message;
      } else if (error is RecordingDeleteException) {
        message = error.message;
      } else {
        message =
            'Der Löschvorgang konnte nicht bestätigt werden. '
            'Die Liste wird aktualisiert.';
      }
      return RecordingDeleteOutcome._(message: message, shouldReload: true);
    } finally {
      _deletingRecordingIds.remove(recordingId);
      if (!_disposed) notifyListeners();
    }
  }

  /// Zeigt an, ob der Controller den Abschluss einer Analyse für diese ID beobachtet.
  bool isAnalysisPending(String recordingId) =>
      _analysisObserver.isPending(recordingId);

  /// Liefert den Hinweis, falls der Analysestatus zuletzt nicht aktualisiert werden konnte.
  String? get pollingErrorMessage => _pollingErrorMessage;

  /// Registriert einen bestätigten Versuch ohne weiteren Start-POST.
  /// Die View veranlasst den ersten Listenabruf ausdrücklich über load().
  void observeAnalysis(
    String recordingId, {
    bool reanalyze = false,
    String? analysisAttemptId,
  }) {
    if (_observeAnalysis(
      recordingId,
      reanalyze: reanalyze,
      analysisAttemptId: analysisAttemptId,
    )) {
      notifyListeners();
    }
  }

  /// Registriert den Versuch vor der Benachrichtigung über die gesamte Aktion.
  bool _observeAnalysis(
    String recordingId, {
    bool reanalyze = false,
    String? analysisAttemptId,
  }) {
    if (_disposed || isDeleted(recordingId)) return false;
    _analysisObserver.observe(
      recordingId,
      reanalyze: reanalyze,
      analysisAttemptId: analysisAttemptId,
    );
    return true;
  }

  Future<void> _pollAnalysisStatuses(
    void Function(List<Recording>) reconcile,
  ) async {
    final result = await load(background: true);
    if (result == null || !isCurrent(result)) return;

    final error = result.error;
    if (error != null) {
      if (error is ApiTimeoutException) {
        _pollingErrorMessage =
            'Analysestatus konnte wegen einer Zeitüberschreitung nicht '
            'aktualisiert werden. Die angezeigten Daten können veraltet sein. '
            'Neuer Versuch erfolgt automatisch.';
        notifyListeners();
      } else {
        debugPrint('Analysestatus konnte nicht aktualisiert werden: $error');
      }
      return;
    }

    _pollingErrorMessage = null;
    reconcile(result.recordings!);
    // load() publiziert die Liste; jetzt auch Abschluss und Warnung publizieren.
    notifyListeners();
  }

  /// Liefert den Ladezustand, nach dem die View zwischen Liste, Warteanzeige und Fehler
  /// wechselt.
  RecordingsLoadStatus get status => _status;

  /// Gibt der View die zuletzt übernommenen Aufnahmen für ihre Liste.
  List<Recording> get recordings => _recordings;

  /// Liefert den Fehler des Listenabrufs, falls der Bestand nicht geladen werden konnte.
  Object? get error => _error;

  /// Sucht im aktuell angezeigten Bestand die Aufnahme mit der gewünschten ID.
  Recording? recordingById(String id) {
    for (final recording in _recordings) {
      if (recording.id == id) return recording;
    }
    return null;
  }

  /// Prüft, ob der Controller eine bestätigte Löschung für diese ID vermerkt hat.
  bool isDeleted(String id) => _deletedIds.contains(id);

  /// Prüft Herkunft und Abrufnummer, bevor die View ein Ladeergebnis weiterverwendet.
  bool isCurrent(RecordingsLoadResult result) =>
      !_disposed &&
      identical(result._owner, this) &&
      result._version == _loadVersion;

  /// foreground: Lade-/Fehlerzustand für die Oberfläche aktualisieren.
  /// background: die sichtbare Liste während des Abrufs erhalten.
  /// Veraltete Antworten werden unabhängig von Erfolg oder Fehler verworfen.
  Future<RecordingsLoadResult?> load({bool background = false}) async {
    if (_disposed) return null;

    // Ein Poll darf einen offenen Vordergrundabruf nicht überholen und dessen
    // Ladezustand bei einem eigenen Fehler dauerhaft stehen lassen.
    if (background &&
        (_status == RecordingsLoadStatus.idle ||
            _status == RecordingsLoadStatus.loading)) {
      return null;
    }

    // Die Nummer wird vor dem Warten vergeben. Dadurch zählt die Reihenfolge der
    // gestarteten Abrufe auch dann, wenn ihre HTTP-Antworten vertauscht eintreffen.
    final version = ++_loadVersion;
    if (!background) {
      _status = RecordingsLoadStatus.loading;
      _error = null;
      notifyListeners();
    }

    try {
      final response = await _api.getRecordings();
      if (!_accepts(version)) return null;

      _recordings = List<Recording>.unmodifiable(
        response.where((recording) => !isDeleted(recording.id)),
      );
      _status = RecordingsLoadStatus.ready;
      _error = null;
      // Nur aktuelle Listen dürfen neue serverseitige Aufträge entdecken.
      _analysisObserver.discover(_recordings);
      final result = RecordingsLoadResult._(
        owner: this,
        version: version,
        recordings: _recordings,
      );
      notifyListeners();
      return result;
    } catch (error) {
      if (!_accepts(version)) return null;

      if (!background) {
        _status = RecordingsLoadStatus.failed;
        _error = error;
        notifyListeners();
      }
      return RecordingsLoadResult._(
        owner: this,
        version: version,
        error: error,
      );
    }
  }

  /// Lädt die Liste nach einem fehlgeschlagenen Abruf erneut. Der sofort gesetzte
  /// Ladezustand verhindert, dass ein alter Callback einen zweiten Abruf startet.
  Future<RecordingsLoadResult?> retry() async {
    if (_disposed || _status != RecordingsLoadStatus.failed) return null;
    return load();
  }

  /// Entwertet bereits gestartete GETs vor einer Mutation; startet keinen GET.
  void invalidateLoads() {
    if (_disposed) return;
    ++_loadVersion;
  }

  /// Entfernt die bestätigt gelöschte Aufnahme aus der Liste, beendet ihre
  /// Statusbeobachtung und entwertet ausstehende Abrufe für die Anzeige.
  void markDeleted(String id) {
    if (_disposed || !_deletedIds.add(id)) return;
    _resultActionVersions[id] = (_resultActionVersions[id] ?? 0) + 1;
    invalidateLoads();
    _analysisObserver.forget(id);
    if (!_analysisObserver.hasObservations) _pollingErrorMessage = null;
    _recordings = List<Recording>.unmodifiable(
      _recordings.where((recording) => recording.id != id),
    );
    notifyListeners();
  }

  /// Prüft, ob die Abrufnummer noch zur jüngsten Anfrage dieses aktiven Controllers gehört.
  bool _accepts(int version) => !_disposed && version == _loadVersion;

  /// Stoppt die Statusbeobachtung und verhindert Aktualisierungen nach dem Schließen der
  /// Ansicht.
  @override
  void dispose() {
    _disposed = true;
    _analysisObserver.dispose();
    _resultActionVersions.clear();
    _pollingErrorMessage = null;
    ++_loadVersion;
    // Der HTTP-Client gehört weiterhin dem App-Einstieg in main.dart.
    super.dispose();
  }
}
