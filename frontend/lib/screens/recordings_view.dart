// Verbindet die Aufnahmenansicht und ihre Aktionen mit dem Controller.

import 'package:flutter/material.dart';
import 'dart:async';
import '../controllers/recordings_controller.dart';
import '../models/recording.dart';
import '../services/recordings_api.dart';
import '../services/api_request.dart';
import '../services/audio_file_picker.dart';
import '../widgets/analysis_results_dialog.dart';
import '../widgets/recording_list_item.dart';
import '../widgets/recording_context_dialog.dart';
import '../widgets/recordings_table_layout.dart';
import 'package:frontend/services/analysis_api.dart';

// Bestehende Imports über View/Screen bleiben für den Picker-Typ gültig.
export '../services/audio_file_picker.dart' show PickAudioFile;

/// Stellt den Datenbestand dar und verarbeitet seine Bedienaktionen.
class RecordingsView extends StatefulWidget {
  final RecordingsApi api;
  final PickAudioFile? pickAudioFile;
  final AnalysisApi? analysisApi;

  /// Übernimmt die Dienste und die Dateiauswahl für die Arbeit mit dem Aufnahmebestand.
  const RecordingsView({
    super.key,
    required this.api,
    this.pickAudioFile,
    this.analysisApi,
  });

  /// Erzeugt den Zustand der Datenansicht, der den Aufnahmencontroller verwaltet.
  @override
  State<RecordingsView> createState() => _RecordingsViewState();
}

/// Bindet den Controller an die Datenansicht und öffnet Dialoge für ihre
/// Aktionen.
class _RecordingsViewState extends State<RecordingsView> {
  late final RecordingsController _recordingsController;

  /// Bindet die View an den Controller und stößt den ersten Listenabruf an.
  @override
  void initState() {
    super.initState();
    // Die View besitzt den Controller. Beim Öffnen stößt sie den ersten Listenabruf
    // an und meldet sich für spätere Änderungen an.
    _recordingsController = RecordingsController(
      api: widget.api,
      analysisApi: widget.analysisApi,
    )..addListener(_onRecordingsChanged);
    unawaited(_recordingsController.load());
  }

  /// Veranlasst Flutter, Änderungen am Controller in der Aufnahmeansicht anzuzeigen.
  void _onRecordingsChanged() {
    // notifyListeners im Controller führt hierher. setState veranlasst Flutter, die
    // Ansicht mit der neuen Liste bzw. dem neuen Ladezustand aufzubauen.
    if (mounted) setState(() {});
  }

  /// Entfernt die View als Listener und gibt ihren Controller frei.
  @override
  void dispose() {
    _recordingsController.removeListener(_onRecordingsChanged);
    _recordingsController.dispose();
    super.dispose();
  }

  /// Öffnet den Dialog für Aufnahmezeit und Ort und aktualisiert die Liste nach dem Speichern.
  Future<void> _editRecordingContext(Recording recording) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RecordingContextDialog(
        recording: recording,
        onSave: (changes) =>
            widget.api.updateRecordingContext(recording.id, changes),
      ),
    );
    if (saved == true && mounted) await _refreshRecordings();
  }

  /// Fragt nach, ob die ausgewählte Aufnahme mit ihren Ergebnissen gelöscht werden soll.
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

  /// Übergibt den Löschwunsch an den Controller und zeigt dessen Rückmeldung an.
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

  /// Veranlasst einen erneuten Listenabruf nach einem Ladefehler.
  Future<void> _retryLoadRecordings() async {
    await _recordingsController.retry();
  }

  /// Startet Dateiauswahl und Upload und übernimmt die daraus folgenden Meldungen in die
  /// Ansicht.
  Future<void> _uploadRecording() async {
    final outcome = await _recordingsController.upload(
      pickAudioFile: widget.pickAudioFile,
    );
    if (!mounted || outcome == null) return;

    // Der Controller meldet, ob der Serverstand neu gelesen werden soll. Über den
    // Snackbar-Text und den Zeitpunkt der Anzeige entscheidet diese View.
    if (outcome.shouldReload) {
      unawaited(_refreshRecordings());
    }
    final message = outcome.message;
    if (message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Aktualisiert einen bereits geladenen Bestand ohne ihn auszublenden.
  Future<void> _refreshRecordings() async {
    if (!mounted) return;
    final background =
        _recordingsController.status == RecordingsLoadStatus.ready;
    final result = await _recordingsController.load(background: background);
    if (!mounted ||
        !background ||
        result == null ||
        !_recordingsController.isCurrent(result)) {
      return;
    }

    final error = result.error;
    if (error == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        persist: false,
        content: Text(
          error is ApiTimeoutException
              ? error.message
              : 'Aufnahmen konnten nicht aktualisiert werden. '
                    'Die angezeigten Daten können veraltet sein.',
        ),
        action: SnackBarAction(
          label: 'Erneut versuchen',
          onPressed: () => unawaited(_refreshRecordings()),
        ),
      ),
    );
  }

  /// Fordert über den Controller die erste Analyse oder eine Wiederholung für diese Aufnahme
  /// an.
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

  /// Lädt die Treffer und öffnet den Ergebnisdialog, sofern der Abruf noch aktuell ist.
  Future<void> _showDetections(String recordingId) async {
    final outcome = await _recordingsController.loadResults(recordingId);
    // Während das Backend antwortet, kann die Ansicht geschlossen oder die Aufnahme
    // gelöscht worden sein. Dann würde der Dialog ein überholtes Ergebnis zeigen.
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

  /// Baut die Datenansicht mit Überschrift, Upload-Aktion und Aufnahmebestand auf.
  @override
  Widget build(BuildContext context) {
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Datenbestand', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 6),
        const Text('Audioaufnahmen hochladen und Analyseergebnisse ansehen.'),
      ],
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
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
                  borderRadius: BorderRadius.circular(12),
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
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: _buildRecordings(),
          ),
        ),
      ],
    );
  }

  /// Wählt je nach Ladezustand Warteanzeige, Fehleransicht oder die eigentliche Aufnahmenliste.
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

    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final desktop = RecordingTableLayout.useColumns(
            context,
            constraints.maxWidth,
          );
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 18,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      Text(
                        'Audioaufnahmen',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${recordings.length} ${recordings.length == 1 ? 'Aufnahme' : 'Aufnahmen'}',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (desktop) const RecordingTableHeader(),
              const Divider(height: 1),
              if (pollingErrorMessage != null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(pollingErrorMessage),
                ),
              Expanded(
                child: recordings.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.audio_file_outlined,
                                size: 32,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(height: 12),
                              const Text('Noch keine Aufnahmen vorhanden.'),
                              const SizedBox(height: 6),
                              Text(
                                'Lade eine WAV-Datei hoch, um die Analyse zu starten.',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: recordings.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1, indent: 20, endIndent: 20),
                        itemBuilder: (context, index) {
                          final recording = recordings[index];
                          final recordingId = recording.id;
                          final isStartingAnalysis = _recordingsController
                              .isStartingAnalysis(recordingId);
                          final isAnalysisPending = _recordingsController
                              .isAnalysisPending(recordingId);
                          final isDeleting = _recordingsController.isDeleting(
                            recordingId,
                          );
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
                            onEditContext: () =>
                                _editRecordingContext(recording),
                            onDelete:
                                _recordingsController.canDeleteRecording(
                                  recording,
                                )
                                ? () => _deleteRecording(recording)
                                : null,
                            onStartAnalysis: canStartAnalysis
                                ? () => _startAnalysis(recordingId)
                                : null,
                            onReanalyze: canStartAnalysis
                                ? () => _startAnalysis(
                                    recordingId,
                                    reanalyze: true,
                                  )
                                : null,
                            onShowResults:
                                widget.analysisApi == null || isDeleting
                                ? null
                                : () => _showDetections(recordingId),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
