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

/// Stellt den Datenbestand dar und verarbeitet seine Bedienaktionen.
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

  @override
  void initState() {
    super.initState();
    _recordingsController = RecordingsController(
      api: widget.api,
      analysisApi: widget.analysisApi,
    )..addListener(_onRecordingsChanged);
    unawaited(_recordingsController.load());
  }

  void _onRecordingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _recordingsController.removeListener(_onRecordingsChanged);
    _recordingsController.dispose();
    super.dispose();
  }

  Future<bool?> _confirmDeleteRecording(Recording recording) async {
    if (!mounted) return false;
    return showDialog<bool>(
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
  }

  Future<void> _deleteRecording(Recording recording) async {
    if (!mounted || !_recordingsController.canDeleteRecording(recording)) {
      return;
    }
    // Der Controller sperrt synchron vor dem Aufruf der Bestätigung.
    final outcome = await _recordingsController.deleteRecording(
      recording,
      confirm: _confirmDeleteRecording,
    );
    if (!mounted || outcome == null) return;

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(outcome.message)));
    if (outcome.shouldReload) {
      unawaited(_recordingsController.load());
    }
  }

  Future<void> _retryLoadRecordings() async {
    await _recordingsController.retry();
  }

  Future<void> _uploadRecording() async {
    final outcome = await _recordingsController.upload(
      pickAudioFile: widget.pickAudioFile,
    );
    if (!mounted || outcome == null) return;

    if (outcome.shouldReload) {
      unawaited(_recordingsController.load());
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
    // Auch gespeicherte Callbacks beachten den Löschzustand und eine bereits
    // laufende Beobachtung aus dem Controller.
    if (!mounted ||
        _recordingsController.isAnalysisPending(recordingId) ||
        _recordingsController.isDeleting(recordingId) ||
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

    if (outcome.shouldReload) {
      unawaited(_recordingsController.load());
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(outcome.message)));
  }

  Future<void> _showDetections(String recordingId) async {
    final outcome = await _recordingsController.loadResults(recordingId);
    if (!mounted ||
        outcome == null ||
        !_recordingsController.isCurrentResults(outcome)) {
      return;
    }

    final results = outcome.results;
    if (results != null) {
      showDialog<void>(
        context: context,
        builder: (_) => AnalysisResultsDialog(results: results),
      );
      return;
    }

    final message = outcome.message;
    if (message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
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
    final pollingErrorMessage = _recordingsController.pollingErrorMessage;

    if (recordings.isEmpty) {
      return const Center(child: Text('Noch keine Aufnahmen vorhanden.'));
    }

    return Column(
      children: [
        if (pollingErrorMessage != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(pollingErrorMessage),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: recordings.length,
            itemBuilder: (context, index) {
              final recording = recordings[index];
              final recordingId = recording.id;
              final isStartingAnalysis = _recordingsController
                  .isStartingAnalysis(recordingId);
              final isAnalysisPending = _recordingsController.isAnalysisPending(
                recordingId,
              );
              final isDeleting = _recordingsController.isDeleting(recordingId);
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
                onDelete: _recordingsController.canDeleteRecording(recording)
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
