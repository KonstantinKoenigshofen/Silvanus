import 'dart:async';

import '../models/recording.dart';

/// Ruft die Liste ab und übergibt eine noch aktuelle Antwort an `reconcile`.
typedef PollRecordings =
    Future<void> Function(void Function(List<Recording>) reconcile);

/// Ein ausdrücklich registrierter Versuch erhält eine eigene laufende Kennung.
class _ObservedAnalysis {
  final int version;
  final String? analysisAttemptId;
  final bool awaitingProcessing;

  /// Merkt sich, welchem Analyseversuch die Statusbeobachtung dieser Aufnahme folgt.
  const _ObservedAnalysis({
    required this.version,
    this.analysisAttemptId,
    this.awaitingProcessing = false,
  });
}

/// Verfolgt Analyseversuche mit einem gemeinsamen Timer.
class AnalysisObserver {
  final PollRecordings _pollRecordings;
  final Map<String, _ObservedAnalysis> _observedAnalyses = {};
  int _observationVersion = 0;
  Timer? _analysisPollingTimer;
  bool _isPolling = false;
  bool _disposed = false;

  AnalysisObserver({required PollRecordings pollRecordings})
    : _pollRecordings = pollRecordings;

  bool get hasObservations => _observedAnalyses.isNotEmpty;

  bool isPending(String recordingId) =>
      _observedAnalyses.containsKey(recordingId);

  /// Merkt sich einen durch den Server bestätigten Start.
  void observe(
    String recordingId, {
    bool reanalyze = false,
    String? analysisAttemptId,
  }) {
    if (_disposed) return;
    final attemptId = analysisAttemptId != null && analysisAttemptId.isNotEmpty
        ? analysisAttemptId
        : null;
    _observedAnalyses[recordingId] = _ObservedAnalysis(
      version: ++_observationVersion,
      analysisAttemptId: attemptId,
      awaitingProcessing: reanalyze && attemptId == null,
    );
    _analysisPollingTimer ??= Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_poll()),
    );
  }

  /// Übernimmt weitere wartende oder laufende Versuche aus einer aktuellen Liste.
  void discover(List<Recording> recordings) {
    for (final recording in recordings) {
      if (recording.isAnalysisPending && !isPending(recording.id)) {
        observe(
          recording.id,
          analysisAttemptId: recording.currentAnalysisAttemptId,
        );
      }
    }
  }

  Future<void> _poll() async {
    if (_disposed || _isPolling || !hasObservations) return;
    _isPolling = true;
    final versionAtStart = _observationVersion;
    try {
      await _pollRecordings((recordings) {
        if (!_disposed) _reconcileAnalyses(recordings, versionAtStart);
      });
    } finally {
      _isPolling = false;
    }
  }

  /// Gleicht die beobachteten Versuche mit einer aktuellen Serverliste ab und erkennt
  /// Abschlüsse.
  void _reconcileAnalyses(List<Recording> recordings, int versionAtStart) {
    final byId = {for (final recording in recordings) recording.id: recording};
    for (final entry in _observedAnalyses.entries.toList()) {
      final recordingId = entry.key;
      final observed = entry.value;
      // Ein vor Annahme dieses Versuchs gestarteter GET kann ihn nicht beenden.
      if (observed.version > versionAtStart) continue;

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

  /// Beendet die Beobachtung einer bestätigten Löschung.
  void forget(String recordingId) {
    _observedAnalyses.remove(recordingId);
    _stopPollingIfIdle();
  }

  void _stopPollingIfIdle() {
    if (hasObservations) return;
    _analysisPollingTimer?.cancel();
    _analysisPollingTimer = null;
  }

  void dispose() {
    _disposed = true;
    _observedAnalyses.clear();
    _stopPollingIfIdle();
  }
}
