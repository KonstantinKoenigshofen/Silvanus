import 'package:flutter/foundation.dart';

import '../models/recording.dart';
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

/// Ergebnis eines manuellen Startauftrags; die View übernimmt die Beobachtung.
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

/// Besitzt Listen-, Upload- und Startzustand, aber keine Timer oder UI-Dialoge.
class RecordingsController extends ChangeNotifier {
  final RecordingsApi _api;
  final AnalysisApi? _analysisApi;
  RecordingsLoadStatus _status = RecordingsLoadStatus.idle;
  List<Recording> _recordings = const [];
  Object? _error;
  int _loadVersion = 0;
  bool _disposed = false;
  bool _isUploading = false;
  final Set<String> _deletedIds = {};
  final Set<String> _startingAnalysisIds = {};

  RecordingsController({required RecordingsApi api, AnalysisApi? analysisApi})
    : _api = api,
      _analysisApi = analysisApi;

  bool isStartingAnalysis(String recordingId) =>
      _startingAnalysisIds.contains(recordingId);

  /// Die Sperre betrifft die HTTP-Annahme. Einen angenommenen Versuch
  /// beobachtet bis zur späteren Polling-Auslagerung weiterhin die View.
  Future<AnalysisStartOutcome?> startAnalysis(
    String recordingId, {
    bool reanalyze = false,
  }) async {
    final analysisApi = _analysisApi;
    if (_disposed ||
        analysisApi == null ||
        isDeleted(recordingId) ||
        isStartingAnalysis(recordingId)) {
      return null;
    }

    _startingAnalysisIds.add(recordingId);
    notifyListeners();
    try {
      final attemptId = await analysisApi.startAnalysis(
        recordingId,
        reanalyze: reanalyze,
      );
      if (_disposed || isDeleted(recordingId)) return null;

      // Ältere 202-Antworten ohne Kennung werden weiterhin beobachtet.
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

  /// Führt Auswahl und Upload aus. Die View verarbeitet anschließend das
  /// Ergebnis: Analyse beobachten, Liste nachladen und ggf. Meldung anzeigen.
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
    invalidateLoads();
    _recordings = List<Recording>.unmodifiable(
      _recordings.where((recording) => recording.id != id),
    );
    notifyListeners();
  }

  bool _accepts(int version) => !_disposed && version == _loadVersion;

  @override
  void dispose() {
    _disposed = true;
    ++_loadVersion;
    // Der HTTP-Client gehört weiterhin dem App-Einstieg in main.dart.
    super.dispose();
  }
}
