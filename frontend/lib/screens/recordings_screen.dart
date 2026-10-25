import 'package:flutter/material.dart';
import 'dart:async';
import '../services/recordings_api.dart';
import '../services/api_request.dart';
import 'package:frontend/services/analysis_api.dart';

typedef PickAudioFile =
    Future<({String filename, List<int> bytes})?> Function();

class RecordingsScreen extends StatefulWidget {
  final RecordingsApi api;
  final PickAudioFile? pickAudioFile;
  final AnalysisApi? analysisApi;

  const RecordingsScreen({
    super.key,
    required this.api,
    this.pickAudioFile,
    this.analysisApi,
  });

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  late Future<List<Map<String, dynamic>>> _recordingsFuture;

  bool _isRetryingRecordings = false;
  bool _isUploading = false;

  // Timer für die automatische Statusaktualisierung
  Timer? _analysisPollingTimer;

  // Aufnahmen, deren Analyse wir beobachten
  final Set<String> _pendingAnalysisIds = {};

  // Aufnahmen, deren HTTP-Startauftrag gerade auf eine Antwort wartet.
  final Set<String> _startingAnalysisIds = {};

  final Map<String, String> _pendingAttemptIds = {};

  // Verhindert überlappende Listenabrufe
  bool _isPolling = false;

  String? _pollingErrorMessage;

  // Reanalysen, bei denen wir den neuen
  // processing-Status noch nicht gesehen haben.
  final Set<String> _reanalysesAwaitingProcessing = {};

  @override
  void initState() {
    super.initState();
    _recordingsFuture = _loadRecordings();
  }

  @override
  void dispose() {
    _analysisPollingTimer?.cancel();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _loadRecordings() async {
    final recordings = await widget.api.getRecordings();

    if (!mounted) return recordings;

    for (final recording in recordings) {
      final status = recording['status'];
      if (status != 'processing' && status != 'queued') continue;

      final recordingId = recording['id'];
      if (recordingId is! String ||
          recordingId.isEmpty ||
          _pendingAnalysisIds.contains(recordingId)) {
        continue;
      }

      final currentAttemptId = recording['current_analysis_attempt_id'];

      // Wartende oder laufende Analyse beobachten, ohne sie neu zu starten.
      _startAnalysisPolling(
        recordingId,
        analysisAttemptId:
            currentAttemptId is String && currentAttemptId.isNotEmpty
            ? currentAttemptId
            : null,
      );
    }

    return recordings;
  }

  Future<void> _retryLoadRecordings() async {
    // Auch mehrere Aufrufe vor dem nächsten Widget-Neuaufbau abfangen.
    if (!mounted || _isRetryingRecordings) return;

    final retryFuture = _loadRecordings();
    setState(() {
      _isRetryingRecordings = true;
      _recordingsFuture = retryFuture;
    });

    try {
      await retryFuture;
    } catch (_) {
      // Der FutureBuilder zeigt den Fehler desselben Futures an.
    } finally {
      if (mounted) {
        setState(() {
          _isRetryingRecordings = false;
        });
      }
    }
  }

  Future<void> _uploadRecording() async {
    final picker = widget.pickAudioFile;

    if (picker == null || _isUploading) return;

    setState(() {
      _isUploading = true;
    });

    try {
      // 1. Datei auswählen
      final selectedFile = await picker();

      // Nutzer hat die Auswahl abgebrochen
      if (selectedFile == null) return;

      // 2. Datei an das Backend senden
      final uploadedRecording = await widget.api.uploadRecording(
        filename: selectedFile.filename,
        bytes: selectedFile.bytes,
      );

      if (!mounted) return;

      final analysisStatus = uploadedRecording['analysis_status'];
      final recordingId = uploadedRecording['id'];
      final analysisAttemptId = uploadedRecording['analysis_attempt_id'];

      if (analysisStatus == 'queued' &&
          recordingId is String &&
          recordingId.isNotEmpty &&
          analysisAttemptId is String &&
          analysisAttemptId.isNotEmpty) {
        // Das Backend hat die Analyse bereits eingereiht.
        // Flutter beobachtet nur den Abschluss dieses Auftrags.
        _startAnalysisPolling(
          recordingId,
          analysisAttemptId: analysisAttemptId,
        );
      }

      // 3. Aufnahmenliste aktualisieren
      setState(() {
        _recordingsFuture = _loadRecordings();
      });

      if (analysisStatus == 'not_queued') {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Aufnahme gespeichert. Die Analyse konnte nicht '
              'eingereiht werden. Bitte später erneut starten.',
            ),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;

      final String message;

      if (error is ApiTimeoutException) {
        message = error.message;
        // Der Upload könnte trotz fehlender Antwort gespeichert worden sein.
        // Nur lesen; niemals automatisch noch einmal hochladen.
        setState(() {
          _recordingsFuture = _loadRecordings();
        });
      } else if (error is RecordingTooLargeException) {
        message = 'Die Datei ist zu groß (maximal 50 MiB).';
      } else {
        message = 'Upload fehlgeschlagen.';
      }

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
        });
      }
    }
  }

  Future<void> _startAnalysis(
    String recordingId, {
    bool reanalyze = false,
  }) async {
    final analysisApi = widget.analysisApi;

    // Auch zwei Aufrufe vor dem nächsten Widget-Neuaufbau abfangen.
    if (!mounted ||
        analysisApi == null ||
        _startingAnalysisIds.contains(recordingId) ||
        _pendingAnalysisIds.contains(recordingId)) {
      return;
    }

    setState(() {
      _startingAnalysisIds.add(recordingId);
    });

    try {
      // Analyseauftrag per HTTP starten
      final analysisAttemptId = await analysisApi.startAnalysis(
        recordingId,
        reanalyze: reanalyze,
      );

      if (!mounted) return;

      // Bei Erstanalysen können wir zuverlässig
      // auf den neuen Status done/failed warten.
      //
      // Bei Reanalysen könnte der alte Status done
      // das Polling vorzeitig beenden.
      _startAnalysisPolling(
        recordingId,
        reanalyze: reanalyze,
        analysisAttemptId: analysisAttemptId,
      );

      // Erfolgreiche Annahme des Auftrags anzeigen
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Analyse eingereiht')));
    } on ApiTimeoutException catch (error) {
      if (!mounted) return;

      // Annahme unklar: Serverzustand lesen, keinen weiteren POST senden.
      setState(() {
        _recordingsFuture = _loadRecordings();
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } on AnalysisApiException catch (error) {
      if (!mounted) return;

      // Fehlermeldung des Backends anzeigen
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      if (!mounted) return;

      // Beispielsweise ein Verbindungsfehler
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Verbindung zum Backend fehlgeschlagen')),
      );
    } finally {
      if (mounted) {
        setState(() {
          // Ein angenommener Auftrag bleibt separat im Polling vermerkt.
          _startingAnalysisIds.remove(recordingId);
        });
      }
    }
  }

  Future<void> _showDetections(String recordingId) async {
    final analysisApi = widget.analysisApi;

    if (analysisApi == null) {
      return;
    }

    try {
      // 1. Ergebnisse vom Backend abrufen
      final results = await analysisApi.getDetections(recordingId);

      if (!mounted) return;

      // 2. Erkennungen aus der API-Antwort lesen
      final detections = results['detections'] as List;

      // 3. Ergebnisse in einem Dialog anzeigen
      showDialog<void>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: const Text('Erkannte Vogelarten'),
            content: SizedBox(
              width: 500,
              height: 300,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // NEU: Hinweis bei Ergebnissen einer
                  // früheren erfolgreichen Analyse.
                  if (results['results_state'] == 'previous') ...[
                    const Row(
                      children: [
                        Icon(Icons.warning_amber_outlined),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Ergebnisse einer früheren Analyse',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Die letzte Analyse war nicht erfolgreich. '
                      'Die angezeigten Erkennungen stammen aus '
                      'einer früheren erfolgreichen Analyse.',
                    ),
                    const SizedBox(height: 16),
                  ],

                  // Bestehende Ergebnisliste
                  Expanded(
                    child: detections.isEmpty
                        ? const Center(child: Text('Keine Vogelarten erkannt'))
                        : ListView.builder(
                            itemCount: detections.length,
                            itemBuilder: (context, index) {
                              final detection =
                                  detections[index] as Map<String, dynamic>;

                              final confidence =
                                  (detection['confidence'] as num).toDouble();

                              final startSeconds =
                                  (detection['start_seconds'] as num)
                                      .toDouble();

                              final endSeconds =
                                  (detection['end_seconds'] as num).toDouble();

                              final confidenceText =
                                  '${(confidence * 100).toStringAsFixed(2).replaceAll('.', ',')} %';

                              final startText = startSeconds
                                  .toStringAsFixed(2)
                                  .replaceAll('.', ',');

                              final endText = endSeconds
                                  .toStringAsFixed(2)
                                  .replaceAll('.', ',');

                              return ListTile(
                                title: Text(
                                  detection['species_name'].toString(),
                                ),
                                subtitle: Text('$startText–$endText s'),
                                trailing: Text(
                                  confidenceText,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('Schließen'),
              ),
            ],
          );
        },
      );
    } on ApiTimeoutException catch (error) {
      if (!mounted) return;

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } on AnalysisApiException catch (error) {
      if (!mounted) return;

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      if (!mounted) return;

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
      // 1. Aktuelle Aufnahmen direkt vom Backend abrufen
      final recordings = await _loadRecordings();

      if (!mounted) return;

      // 2. FutureBuilder mit den neuen Daten aktualisieren
      setState(() {
        _recordingsFuture = Future.value(recordings);
        _pollingErrorMessage = null;
      });

      // 3. Status der aktualisierten Aufnahmen ermitteln
      final recordingsById = {
        for (final recording in recordings)
          recording['id'].toString(): recording,
      };

      _pendingAnalysisIds.removeWhere((recordingId) {
        final recording = recordingsById[recordingId];

        // Aufnahme wurde möglicherweise gelöscht.
        if (recording == null) {
          _pendingAttemptIds.remove(recordingId);
          _reanalysesAwaitingProcessing.remove(recordingId);
          return true;
        }

        final status = recording['status']?.toString();
        final expectedAttemptId = _pendingAttemptIds[recordingId];

        // NEU: Wenn wir die Kennung des aktuellen
        // Auftrags kennen, verwenden wir sie.
        if (expectedAttemptId != null) {
          final completedAttemptId =
              recording['last_completed_analysis_attempt_id'];

          // Noch nicht derselbe Auftrag abgeschlossen.
          // Auch ein alter Status "done" zählt nicht!
          if (completedAttemptId != expectedAttemptId) {
            return false;
          }

          // Genau unser neuer Auftrag ist abgeschlossen.
          if (status == 'done' || status == 'failed') {
            _pendingAttemptIds.remove(recordingId);
            _reanalysesAwaitingProcessing.remove(recordingId);
            return true;
          }

          return false;
        }

        // Rückwärtskompatibilität:
        // Ältere Mock-Antworten ohne Analysekennung.
        if (_reanalysesAwaitingProcessing.contains(recordingId)) {
          if (status == 'processing') {
            _reanalysesAwaitingProcessing.remove(recordingId);
          }

          return false;
        }

        return status == 'done' || status == 'failed';
      });

      // 5. Polling stoppen, wenn keine Aufträge mehr offen sind
      if (_pendingAnalysisIds.isEmpty) {
        _analysisPollingTimer?.cancel();
        _analysisPollingTimer = null;
      }
    } on ApiTimeoutException {
      if (!mounted) return;

      // Die letzte erfolgreiche Liste bleibt sichtbar. Keine Snackbarflut.
      setState(() {
        _pollingErrorMessage =
            'Analysestatus konnte wegen einer Zeitüberschreitung nicht '
            'aktualisiert werden. Die angezeigten Daten können veraltet sein. '
            'Neuer Versuch erfolgt automatisch.';
      });
    } catch (error) {
      // Ein vorübergehender Netzwerkfehler
      // soll das Polling nicht beenden.
      debugPrint(
        'Analysestatus konnte nicht aktualisiert werden: '
        '$error',
      );
    } finally {
      _isPolling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Silvanus')),

      // Unser neuer Upload-Button
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _isUploading || widget.pickAudioFile == null
            ? null
            : _uploadRecording,
        icon: const Icon(Icons.upload_file),
        label: Text(
          _isUploading ? 'Wird hochgeladen...' : 'Aufnahme hochladen',
        ),
      ),

      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _recordingsFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            final error = snapshot.error;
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
                      onPressed: _isRetryingRecordings
                          ? null
                          : _retryLoadRecordings,
                      child: const Text('Erneut versuchen'),
                    ),
                  ],
                ),
              ),
            );
          }

          final recordings = snapshot.data ?? [];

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
                    final recordingId = recording['id'].toString();
                    final isStartingAnalysis = _startingAnalysisIds.contains(
                      recordingId,
                    );
                    final isAnalysisPending = _pendingAnalysisIds.contains(
                      recordingId,
                    );
                    final canStartAnalysis =
                        widget.analysisApi != null &&
                        !isStartingAnalysis &&
                        !isAnalysisPending;
                    final isQueued =
                        recording['status'] == 'queued' ||
                        (recording['status'] == 'uploaded' &&
                            isAnalysisPending);

                    return ListTile(
                      leading: const Icon(Icons.audiotrack),
                      title: Text(
                        recording['filename']?.toString() ?? 'Unbekannt',
                      ),
                      subtitle: Text(
                        isQueued
                            ? 'Eingereiht'
                            : recording['status'] == 'uploaded'
                            ? 'Hochgeladen'
                            : recording['status']?.toString() ??
                                  'Unbekannter Status',
                      ),
                      trailing: recording['status'] == 'uploaded' && !isQueued
                          ? OutlinedButton(
                              onPressed: canStartAnalysis
                                  ? () => _startAnalysis(recordingId)
                                  : null,
                              child: Text(
                                isStartingAnalysis
                                    ? 'Wird angefordert...'
                                    : 'Analyse starten',
                              ),
                            )
                          : (recording['status'] == 'done' ||
                                recording['status'] == 'failed')
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Vorhandene Ergebnisse öffnen
                                OutlinedButton(
                                  onPressed: widget.analysisApi == null
                                      ? null
                                      : () => _showDetections(
                                          recording['id'].toString(),
                                        ),
                                  child: const Text('Ergebnisse anzeigen'),
                                ),

                                const SizedBox(width: 8),

                                // NEU: Reanalyse starten
                                OutlinedButton(
                                  onPressed: canStartAnalysis
                                      ? () => _startAnalysis(
                                          recordingId,
                                          reanalyze: true,
                                        )
                                      : null,
                                  child: Text(
                                    isStartingAnalysis
                                        ? 'Wird angefordert...'
                                        : 'Erneut analysieren',
                                  ),
                                ),
                              ],
                            )
                          : null,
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
