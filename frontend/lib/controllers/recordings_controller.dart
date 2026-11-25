import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/recording.dart';
import '../models/analysis_results.dart';
import '../services/recordings_api.dart';
import '../services/analysis_api.dart';
import '../services/api_request.dart';
import '../services/audio_file_picker.dart';

enum RecordingsLoadStatus { idle, loading, ready, failed }

/// Ein Abrufresultat mit interner Herkunfts- und Reihenfolgekennung.
/// Vor weiteren Aktionen nach einem await nochmals isCurrent prüfen.
class RecordingsLoadResult {
  final Object _owner;
  final int _version;
  final List<Recording>? recordings;
  final Object? error;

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

  const AnalysisStartOutcome._({
    required this.message,
    this.shouldReload = false,
    this.analysisToObserve,
  });
}

/// Die Oberfläche stellt die Löschfrage und liefert die Benutzerentscheidung.
typedef ConfirmRecordingDeletion = Future<bool?> Function(Recording recording);

class RecordingDeleteOutcome {
  final String message;
  final bool shouldReload;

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

/// Ein ausdrücklich registrierter Versuch erhält eine eigene laufende Kennung.
class _ObservedAnalysis {
  final int version;
  final String? analysisAttemptId;
  final bool awaitingProcessing;

  const _ObservedAnalysis({
    required this.version,
    this.analysisAttemptId,
    this.awaitingProcessing = false,
  });
}

/// Verwaltet Datenabläufe und Analysebeobachtung; UI-Dialoge bleiben in der View.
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
  final Map<String, _ObservedAnalysis> _observedAnalyses = {};
  int _observationVersion = 0;
  Timer? _analysisPollingTimer;
  bool _isPolling = false;
  String? _pollingErrorMessage;

  RecordingsController({required RecordingsApi api, AnalysisApi? analysisApi})
    : _api = api,
      _analysisApi = analysisApi;

  bool isStartingAnalysis(String recordingId) =>
      _startingAnalysisIds.contains(recordingId);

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

  bool _isResultsVersionCurrent(String recordingId, int version) =>
      !_disposed &&
      !isDeleting(recordingId) &&
      !isDeleted(recordingId) &&
      (_resultActionVersions[recordingId] ?? 0) == version;

  /// Auch nach dem await in der View nochmals prüfen, bevor UI gezeigt wird.
  bool isCurrentResults(AnalysisResultsOutcome outcome) =>
      identical(outcome._owner, this) &&
      _isResultsVersionCurrent(outcome._recordingId, outcome._actionVersion);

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

  bool isDeleting(String recordingId) =>
      _deletingRecordingIds.contains(recordingId);

  bool _hasActiveAnalysis(Recording recording) {
    final attemptId = recording.currentAnalysisAttemptId;
    return recording.isAnalysisPending ||
        (attemptId != null && attemptId.isNotEmpty) ||
        isStartingAnalysis(recording.id) ||
        isAnalysisPending(recording.id);
  }

  // Ohne die eigene Dialog-/HTTP-Sperre: auch nach confirm erneut verwendbar.
  bool _hasDeletableState(Recording recording) {
    final knownRemovableStatus =
        recording.status == RecordingStatus.uploaded ||
        recording.isAnalysisFinished;
    return knownRemovableStatus &&
        !_hasActiveAnalysis(recording) &&
        !isDeleted(recording.id);
  }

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

  bool isAnalysisPending(String recordingId) =>
      _observedAnalyses.containsKey(recordingId);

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

  // Interne Aufrufer veröffentlichen ihren Gesamtzustand anschließend selbst.
  bool _observeAnalysis(
    String recordingId, {
    bool reanalyze = false,
    String? analysisAttemptId,
  }) {
    if (_disposed || isDeleted(recordingId)) return false;
    final attemptId = analysisAttemptId != null && analysisAttemptId.isNotEmpty
        ? analysisAttemptId
        : null;
    _observedAnalyses[recordingId] = _ObservedAnalysis(
      version: ++_observationVersion,
      analysisAttemptId: attemptId,
      awaitingProcessing: reanalyze && attemptId == null,
    );
    // Ein gemeinsamer Timer fragt alle zwei Sekunden die Liste ab, solange Analysen
    // beobachtet werden. Jeder Abruf kann mehrere Aufnahmen zugleich aktualisieren.
    _analysisPollingTimer ??= Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_pollAnalysisStatuses()),
    );
    return true;
  }

  // Auch ein bereits vor dem Öffnen der App gestarteter Auftrag taucht in der
  // Liste auf. Für solche Aufnahmen beginnt die Statusbeobachtung hier.
  void _discoverAnalyses(List<Recording> recordings) {
    for (final recording in recordings) {
      if (!recording.isAnalysisPending || isAnalysisPending(recording.id)) {
        continue;
      }
      // Einen aus Start/Upload bekannten Versuch nicht durch Listendaten ersetzen.
      _observeAnalysis(
        recording.id,
        analysisAttemptId: recording.currentAnalysisAttemptId,
      );
    }
  }

  Future<void> _pollAnalysisStatuses() async {
    if (_disposed || _isPolling || _observedAnalyses.isEmpty) return;
    _isPolling = true;
    final observationVersions = {
      for (final entry in _observedAnalyses.entries)
        entry.key: entry.value.version,
    };

    try {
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
      _reconcileAnalyses(result.recordings!, observationVersions);
      // load() publiziert die Liste; jetzt auch Abschluss und Warnung publizieren.
      notifyListeners();
    } finally {
      _isPolling = false;
    }
  }

  void _reconcileAnalyses(
    List<Recording> recordings,
    Map<String, int> observationVersions,
  ) {
    final byId = {for (final recording in recordings) recording.id: recording};
    for (final entry in _observedAnalyses.entries.toList()) {
      final recordingId = entry.key;
      final observed = entry.value;
      // Ein vor Annahme dieses Versuchs gestarteter GET kann ihn nicht beenden.
      if (observationVersions[recordingId] != observed.version) continue;

      final recording = byId[recordingId];
      if (recording == null) {
        _observedAnalyses.remove(recordingId);
        continue;
      }
      final expectedAttemptId = observed.analysisAttemptId;
      if (expectedAttemptId != null) {
        final currentAttemptId = recording.currentAnalysisAttemptId;
        if (currentAttemptId != null && currentAttemptId.isNotEmpty) {
          if (recording.isAnalysisPending &&
              currentAttemptId != expectedAttemptId) {
            _observedAnalyses[recordingId] = _ObservedAnalysis(
              version: observed.version,
              analysisAttemptId: currentAttemptId,
            );
          }
          continue;
        }
        final completedAttemptId = recording.lastCompletedAnalysisAttemptId;
        // Dieser GET begann nach Registrierung des Versuchs und ist noch aktuell.
        // Sein Endstatus gilt auch, wenn ein anderer Client inzwischen weitere
        // Versuche beendet hat. UUIDs haben keine zeitliche Reihenfolge; nur auf
        // die eigene Abschlusskennung zu warten könnte daher endlos blockieren.
        if (recording.isAnalysisFinished &&
            completedAttemptId != null &&
            completedAttemptId.isNotEmpty) {
          _observedAnalyses.remove(recordingId);
        }
        continue;
      }
      if (observed.awaitingProcessing) {
        if (recording.status == RecordingStatus.processing) {
          _observedAnalyses[recordingId] = _ObservedAnalysis(
            version: observed.version,
          );
        }
        continue;
      }
      if (recording.isAnalysisFinished) {
        _observedAnalyses.remove(recordingId);
      }
    }
    _stopPollingIfIdle();
  }

  void _stopPollingIfIdle() {
    if (_observedAnalyses.isNotEmpty) return;
    _analysisPollingTimer?.cancel();
    _analysisPollingTimer = null;
    _pollingErrorMessage = null;
  }

  RecordingsLoadStatus get status => _status;
  List<Recording> get recordings => _recordings;
  Object? get error => _error;

  Recording? recordingById(String id) {
    for (final recording in _recordings) {
      if (recording.id == id) return recording;
    }
    return null;
  }

  bool isDeleted(String id) => _deletedIds.contains(id);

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
      _discoverAnalyses(_recordings);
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

  /// Der synchron gesetzte Ladezustand sperrt auch gespeicherte alte Callbacks.
  Future<RecordingsLoadResult?> retry() async {
    if (_disposed || _status != RecordingsLoadStatus.failed) return null;
    return load();
  }

  /// Entwertet bereits gestartete GETs vor einer Mutation; startet keinen GET.
  void invalidateLoads() {
    if (_disposed) return;
    ++_loadVersion;
  }

  /// Erst nach bestätigtem Löscherfolg aufrufen, nicht bei unklarem Transport.
  void markDeleted(String id) {
    if (_disposed || !_deletedIds.add(id)) return;
    _resultActionVersions[id] = (_resultActionVersions[id] ?? 0) + 1;
    invalidateLoads();
    _observedAnalyses.remove(id);
    _stopPollingIfIdle();
    _recordings = List<Recording>.unmodifiable(
      _recordings.where((recording) => recording.id != id),
    );
    notifyListeners();
  }

  bool _accepts(int version) => !_disposed && version == _loadVersion;

  @override
  void dispose() {
    _disposed = true;
    _analysisPollingTimer?.cancel();
    _analysisPollingTimer = null;
    _observedAnalyses.clear();
    _resultActionVersions.clear();
    _pollingErrorMessage = null;
    ++_loadVersion;
    // Der HTTP-Client gehört weiterhin dem App-Einstieg in main.dart.
    super.dispose();
  }
}
