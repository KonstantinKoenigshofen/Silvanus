import 'package:flutter/material.dart';
import 'dart:async';
import '../controllers/recordings_controller.dart';
import '../models/recording.dart';
import '../services/recordings_api.dart';
import '../services/api_request.dart';
import '../services/audio_file_picker.dart';
import '../widgets/analysis_results_dialog.dart';
import '../widgets/recording_list_item.dart';
import 'package:frontend/services/analysis_api.dart';

// Bestehende Imports über View/Screen bleiben für den Picker-Typ gültig.
export '../services/audio_file_picker.dart' show PickAudioFile;

/// Verwaltet die Aufnahmeabläufe unabhängig von der App-Navigation.
class RecordingsView extends StatefulWidget {
  final RecordingsApi api;
  final PickAudioFile? pickAudioFile;
  final AnalysisApi? analysisApi;

  const RecordingsView({
    super.key,
    required this.api,
    this.pickAudioFile,
    this.analysisApi,
  });

  @override
  State<RecordingsView> createState() => _RecordingsViewState();
}

class _RecordingsViewState extends State<RecordingsView> {
  late final RecordingsController _recordingsController;

  // Timer für die automatische Statusaktualisierung
  Timer? _analysisPollingTimer;

  // Aufnahmen, deren Analyse wir beobachten
  final Set<String> _pendingAnalysisIds = {};

  // Die Sperre umfasst Bestätigungsdialog und anschließende HTTP-Anfrage.
  final Set<String> _deletingRecordingIds = {};

  // Entwertet Ergebnisabrufe beim Öffnen einer Löschbestätigung je Aufnahme.
  final Map<String, int> _recordingActionVersions = {};

  final Map<String, String> _pendingAttemptIds = {};

  // Verhindert überlappende Polling-Abrufe
  bool _isPolling = false;

  String? _pollingErrorMessage;

  // Reanalysen, bei denen wir den neuen
  // processing-Status noch nicht gesehen haben.
  final Set<String> _reanalysesAwaitingProcessing = {};

  @override
  void initState() {
    super.initState();
    _recordingsController = RecordingsController(
      api: widget.api,
      analysisApi: widget.analysisApi,
    )..addListener(_onRecordingsChanged);
    unawaited(_loadRecordings());
  }

  void _onRecordingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _analysisPollingTimer?.cancel();
    _recordingsController.removeListener(_onRecordingsChanged);
    _recordingsController.dispose();
    super.dispose();
  }

  Future<RecordingsLoadResult?> _loadRecordings({
    bool background = false,
    bool retry = false,
  }) async {
    final result = await (retry
        ? _recordingsController.retry()
        : _recordingsController.load(background: background));
    if (!mounted ||
        result == null ||
        !_recordingsController.isCurrent(result)) {
      return null;
    }
    final recordings = result.recordings;
    if (recordings == null) return result;

    for (final recording in recordings) {
      if (!recording.isAnalysisPending) continue;

      final recordingId = recording.id;
      if (_pendingAnalysisIds.contains(recordingId)) {
        continue;
      }

      final currentAttemptId = recording.currentAnalysisAttemptId;

      // Wartende oder laufende Analyse beobachten, ohne sie neu zu starten.
      _startAnalysisPolling(
        recordingId,
        analysisAttemptId:
            currentAttemptId != null && currentAttemptId.isNotEmpty
            ? currentAttemptId
            : null,
      );
    }

    return result;
  }

  bool _hasActiveAnalysis(Recording recording) {
    final attemptId = recording.currentAnalysisAttemptId;
    return recording.isAnalysisPending ||
        (attemptId != null && attemptId.isNotEmpty) ||
        _recordingsController.isStartingAnalysis(recording.id) ||
        _pendingAnalysisIds.contains(recording.id);
  }

  bool _canDeleteRecording(Recording recording) {
    final knownRemovableStatus =
        recording.status == RecordingStatus.uploaded ||
        recording.isAnalysisFinished;
    return knownRemovableStatus &&
        !_hasActiveAnalysis(recording) &&
        !_deletingRecordingIds.contains(recording.id) &&
        !_recordingsController.isDeleted(recording.id);
  }

  Future<void> _deleteRecording(Recording recording) async {
    if (!mounted) return;
    final recordingId = recording.id;
    final latestRecording =
        _recordingsController.recordingById(recordingId) ?? recording;
    if (!_canDeleteRecording(latestRecording)) return;

    // Synchron sperren: auch gespeicherte alte Callbacks öffnen keinen
    // zweiten Dialog und starten währenddessen keinen Analyseauftrag.
    setState(() {
      _deletingRecordingIds.add(recordingId);
      _recordingActionVersions[recordingId] =
          (_recordingActionVersions[recordingId] ?? 0) + 1;
    });
    var requestSent = false;

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 560),
          title: const Text('Aufnahme löschen?'),
          content: Text(
            '„${recording.filename ?? 'Unbekannte Aufnahme'}“ wird dauerhaft '
            'gelöscht. Dabei werden die gespeicherte WAV-Datei und alle gespeicherten '
            'Analyseergebnisse dieser Aufnahme entfernt.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Abbrechen'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,
                foregroundColor: Theme.of(dialogContext).colorScheme.onError,
              ),
              child: const Text('Endgültig löschen'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;

      // Ein Hintergrundabruf kann während des Dialogs einen neuen Versuch
      // entdeckt haben. Der alte Zeilensnapshot ist dann nicht maßgeblich.
      final currentRecording =
          _recordingsController.recordingById(recordingId) ?? recording;
      final knownRemovableStatus =
          currentRecording.status == RecordingStatus.uploaded ||
          currentRecording.isAnalysisFinished;
      if (!knownRemovableStatus || _hasActiveAnalysis(currentRecording)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Die Aufnahme hat einen laufenden oder wartenden Analyseauftrag '
              'und kann gerade nicht gelöscht werden.',
            ),
          ),
        );
        return;
      }

      // Eine Mutation entwertet auch Polls, bevor der folgende GET beginnt.
      _recordingsController.invalidateLoads();
      requestSent = true;
      await widget.api.deleteRecording(recordingId);
      if (!mounted) return;

      _recordingsController.markDeleted(recordingId);
      _pendingAnalysisIds.remove(recordingId);
      _pendingAttemptIds.remove(recordingId);
      _reanalysesAwaitingProcessing.remove(recordingId);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Aufnahme gelöscht.')));
    } on ApiTimeoutException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } on RecordingDeleteException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Der Löschvorgang konnte nicht bestätigt werden. '
            'Die Liste wird aktualisiert.',
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _deletingRecordingIds.remove(recordingId);
        });
        if (requestSent) {
          // Immer neu lesen, auch nach einem unklaren Transportfehler.
          // Nie aus dem beim Klicken sichtbaren alten Snapshot filtern.
          unawaited(_loadRecordings());
        }
      }
    }
  }

  bool _isResultRequestCurrent(String recordingId, int actionVersion) =>
      !_deletingRecordingIds.contains(recordingId) &&
      !_recordingsController.isDeleted(recordingId) &&
      (_recordingActionVersions[recordingId] ?? 0) == actionVersion;

  Future<void> _retryLoadRecordings() async {
    await _loadRecordings(retry: true);
  }

  Future<void> _uploadRecording() async {
    final outcome = await _recordingsController.upload(
      pickAudioFile: widget.pickAudioFile,
    );
    if (!mounted || outcome == null) return;

    final analysis = outcome.analysisToObserve;
    if (analysis != null) {
      // Das Backend hat den Auftrag schon angenommen: nur beobachten.
      _startAnalysisPolling(
        analysis.recordingId,
        analysisAttemptId: analysis.analysisAttemptId,
      );
    }

    if (outcome.shouldReload) {
      unawaited(_loadRecordings());
    }
    final message = outcome.message;
    if (message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _startAnalysis(
    String recordingId, {
    bool reanalyze = false,
  }) async {
    // Beobachtung und Löschdialog bleiben vorerst in dieser View.
    // Auch gespeicherte Callbacks müssen diese längerfristigen Sperren prüfen.
    if (!mounted ||
        _pendingAnalysisIds.contains(recordingId) ||
        _deletingRecordingIds.contains(recordingId) ||
        _recordingsController.isDeleted(recordingId)) {
      return;
    }

    final outcome = await _recordingsController.startAnalysis(
      recordingId,
      reanalyze: reanalyze,
    );
    if (!mounted ||
        outcome == null ||
        _recordingsController.isDeleted(recordingId)) {
      return;
    }

    final analysis = outcome.analysisToObserve;
    if (analysis != null) {
      _startAnalysisPolling(
        analysis.recordingId,
        reanalyze: analysis.reanalyze,
        analysisAttemptId: analysis.analysisAttemptId,
      );
    }
    if (outcome.shouldReload) {
      unawaited(_loadRecordings());
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(outcome.message)));
  }

  Future<void> _showDetections(String recordingId) async {
    final analysisApi = widget.analysisApi;

    if (analysisApi == null ||
        _deletingRecordingIds.contains(recordingId) ||
        _recordingsController.isDeleted(recordingId)) {
      return;
    }
    final actionVersion = _recordingActionVersions[recordingId] ?? 0;

    try {
      // 1. Ergebnisse vom Backend abrufen
      final results = await analysisApi.getDetections(recordingId);

      if (!mounted || !_isResultRequestCurrent(recordingId, actionVersion)) {
        return;
      }

      // 2. Den Ergebniszustand unabhängig von der Trefferzahl auswerten.
      final resultsState = switch (results['results_state']) {
        'none' => AnalysisResultsState.none,
        'current' => AnalysisResultsState.current,
        'previous' => AnalysisResultsState.previous,
        _ => throw const FormatException('Unbekannter Ergebniszustand'),
      };
      final analysisStatus = results['status'] as String?;
      final detections = (results['detections'] as List)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();

      // 3. Für den Hinweis gilt der Status dieses Ergebnissnapshots.
      showDialog<void>(
        context: context,
        builder: (_) => AnalysisResultsDialog(
          resultsState: resultsState,
          analysisStatus: analysisStatus,
          detections: detections,
        ),
      );
    } on ApiTimeoutException catch (error) {
      if (!mounted || !_isResultRequestCurrent(recordingId, actionVersion)) {
        return;
      }

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } on AnalysisApiException catch (error) {
      if (!mounted || !_isResultRequestCurrent(recordingId, actionVersion)) {
        return;
      }

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      if (!mounted || !_isResultRequestCurrent(recordingId, actionVersion)) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Analyseergebnisse konnten nicht angezeigt werden'),
        ),
      );
    }
  }

  void _startAnalysisPolling(
    String recordingId, {
    bool reanalyze = false,
    String? analysisAttemptId,
  }) {
    if (_recordingsController.isDeleted(recordingId)) return;
    _pendingAnalysisIds.add(recordingId);

    // Die Kennung des neu gestarteten Auftrags merken.
    if (analysisAttemptId != null) {
      _pendingAttemptIds[recordingId] = analysisAttemptId;
    } else {
      _pendingAttemptIds.remove(recordingId);
    }

    // Rückwärtskompatibilität für ältere Testantworten,
    // die noch keine Analysekennung enthalten.
    if (reanalyze) {
      _reanalysesAwaitingProcessing.add(recordingId);
    } else {
      _reanalysesAwaitingProcessing.remove(recordingId);
    }

    _analysisPollingTimer ??= Timer.periodic(
      const Duration(seconds: 2),
      (_) => _pollAnalysisStatuses(),
    );
  }

  Future<void> _pollAnalysisStatuses() async {
    // Keine parallelen HTTP-Abrufe
    if (!mounted || _isPolling || _pendingAnalysisIds.isEmpty) {
      return;
    }

    _isPolling = true;

    try {
      final result = await _loadRecordings(background: true);
      if (!mounted ||
          result == null ||
          !_recordingsController.isCurrent(result)) {
        return;
      }

      final error = result.error;
      if (error != null) {
        if (error is ApiTimeoutException) {
          // Die letzte erfolgreiche Liste bleibt sichtbar. Keine Snackbarflut.
          setState(() {
            _pollingErrorMessage =
                'Analysestatus konnte wegen einer Zeitüberschreitung nicht '
                'aktualisiert werden. Die angezeigten Daten können veraltet sein. '
                'Neuer Versuch erfolgt automatisch.';
          });
        } else {
          debugPrint('Analysestatus konnte nicht aktualisiert werden: $error');
        }
        return;
      }
      final recordings = result.recordings!;
      setState(() {
        _pollingErrorMessage = null;
      });

      // 3. Status der aktualisierten Aufnahmen ermitteln
      final recordingsById = {
        for (final recording in recordings) recording.id: recording,
      };

      _pendingAnalysisIds.removeWhere((recordingId) {
        final recording = recordingsById[recordingId];

        // Aufnahme wurde möglicherweise gelöscht.
        if (recording == null) {
          _pendingAttemptIds.remove(recordingId);
          _reanalysesAwaitingProcessing.remove(recordingId);
          return true;
        }

        final status = recording.status;
        final expectedAttemptId = _pendingAttemptIds[recordingId];

        // NEU: Wenn wir die Kennung des aktuellen
        // Auftrags kennen, verwenden wir sie.
        if (expectedAttemptId != null) {
          final completedAttemptId = recording.lastCompletedAnalysisAttemptId;

          // Noch nicht derselbe Auftrag abgeschlossen.
          // Auch ein alter Status "done" zählt nicht!
          if (completedAttemptId != expectedAttemptId) {
            return false;
          }

          // Genau unser neuer Auftrag ist abgeschlossen.
          if (recording.isAnalysisFinished) {
            _pendingAttemptIds.remove(recordingId);
            _reanalysesAwaitingProcessing.remove(recordingId);
            return true;
          }

          return false;
        }

        // Rückwärtskompatibilität:
        // Ältere Mock-Antworten ohne Analysekennung.
        if (_reanalysesAwaitingProcessing.contains(recordingId)) {
          if (status == RecordingStatus.processing) {
            _reanalysesAwaitingProcessing.remove(recordingId);
          }

          return false;
        }

        return recording.isAnalysisFinished;
      });

      // 5. Polling stoppen, wenn keine Aufträge mehr offen sind
      if (_pendingAnalysisIds.isEmpty) {
        _analysisPollingTimer?.cancel();
        _analysisPollingTimer = null;
      }
    } finally {
      _isPolling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Datenbestand', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        const Text('Audioaufnahmen hochladen und Analyseergebnisse ansehen.'),
      ],
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final uploadButton = FloatingActionButton.extended(
                onPressed:
                    _recordingsController.isUploading ||
                        widget.pickAudioFile == null
                    ? null
                    : _uploadRecording,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                icon: const Icon(Icons.upload_file),
                label: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth > 68
                        ? constraints.maxWidth - 68
                        : 0,
                  ),
                  child: Text(
                    _recordingsController.isUploading
                        ? 'Wird hochgeladen...'
                        : 'Aufnahme hochladen',
                  ),
                ),
              );
              return constraints.maxWidth < 600
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        heading,
                        const SizedBox(height: 16),
                        uploadButton,
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: heading),
                        const SizedBox(width: 24),
                        uploadButton,
                      ],
                    );
            },
          ),
        ),
        Expanded(child: _buildRecordings()),
      ],
    );
  }

  Widget _buildRecordings() {
    final status = _recordingsController.status;
    if (status == RecordingsLoadStatus.idle ||
        status == RecordingsLoadStatus.loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (status == RecordingsLoadStatus.failed) {
      final error = _recordingsController.error;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error is ApiTimeoutException
                    ? error.message
                    : 'Aufnahmen konnten nicht geladen werden.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: _retryLoadRecordings,
                child: const Text('Erneut versuchen'),
              ),
            ],
          ),
        ),
      );
    }

    final recordings = _recordingsController.recordings;

    if (recordings.isEmpty) {
      return const Center(child: Text('Noch keine Aufnahmen vorhanden.'));
    }

    return Column(
      children: [
        if (_pollingErrorMessage != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(_pollingErrorMessage!),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: recordings.length,
            itemBuilder: (context, index) {
              final recording = recordings[index];
              final recordingId = recording.id;
              final isStartingAnalysis = _recordingsController
                  .isStartingAnalysis(recordingId);
              final isAnalysisPending = _pendingAnalysisIds.contains(
                recordingId,
              );
              final isDeleting = _deletingRecordingIds.contains(recordingId);
              final canStartAnalysis =
                  widget.analysisApi != null &&
                  !isStartingAnalysis &&
                  !isAnalysisPending &&
                  !isDeleting;
              return RecordingListItem(
                recording: recording,
                isStartingAnalysis: isStartingAnalysis,
                isAnalysisPending: isAnalysisPending,
                isDeleting: isDeleting,
                onDelete: _canDeleteRecording(recording)
                    ? () => _deleteRecording(recording)
                    : null,
                onStartAnalysis: canStartAnalysis
                    ? () => _startAnalysis(recordingId)
                    : null,
                onReanalyze: canStartAnalysis
                    ? () => _startAnalysis(recordingId, reanalyze: true)
                    : null,
                onShowResults: widget.analysisApi == null || isDeleting
                    ? null
                    : () => _showDetections(recordingId),
              );
            },
          ),
        ),
      ],
    );
  }
}
