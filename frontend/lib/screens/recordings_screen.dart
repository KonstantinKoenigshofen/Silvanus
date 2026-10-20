
import 'package:flutter/material.dart';

import '../services/recordings_api.dart';
import 'package:frontend/services/analysis_api.dart';

typedef PickAudioFile = Future<
    ({String filename, List<int> bytes})?
> Function();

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
  State<RecordingsScreen> createState() =>
      _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  late Future<List<Map<String, dynamic>>> _recordingsFuture;

  bool _isUploading = false;

  @override
  void initState() {
    super.initState();
    _recordingsFuture = widget.api.getRecordings();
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
      await widget.api.uploadRecording(
        filename: selectedFile.filename,
        bytes: selectedFile.bytes,
      );

      if (!mounted) return;

      // 3. Aufnahmenliste aktualisieren
      setState(() {
        _recordingsFuture = widget.api.getRecordings();
      });


    } catch (error) {
      if (!mounted) return;

      final String message;

      if (error is RecordingTooLargeException) {
        message = 'Die Datei ist zu groß (maximal 50 MiB).';
      } else {
        message = 'Upload fehlgeschlagen.';
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
        ),
      );


    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
        });
      }
    }
  }


  Future<void> _startAnalysis(String recordingId) async {
    final analysisApi = widget.analysisApi;

    if (analysisApi == null) {
      return;
    }

    try {
      // Analyseauftrag per HTTP starten
      await analysisApi.startAnalysis(recordingId);

      if (!mounted) return;

      // Erfolgreiche Annahme des Auftrags anzeigen
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Analyse eingereiht'),
        ),
      );
    } on AnalysisApiException catch (error) {
      if (!mounted) return;

      // Fehlermeldung des Backends anzeigen
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.message),
        ),
      );
    } catch (error) {
      if (!mounted) return;

      // Beispielsweise ein Verbindungsfehler
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Verbindung zum Backend fehlgeschlagen',
          ),
        ),
      );
    }
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Silvanus'),
      ),

      // Unser neuer Upload-Button
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _isUploading || widget.pickAudioFile == null
            ? null
            : _uploadRecording,
        icon: const Icon(Icons.upload_file),
        label: Text(
          _isUploading
              ? 'Wird hochgeladen...'
              : 'Aufnahme hochladen',
        ),
      ),

      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _recordingsFuture,
        builder: (context, snapshot) {

          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
              child: CircularProgressIndicator(),
            );
          }

          if (snapshot.hasError) {
            return const Center(
              child: Text(
                'Aufnahmen konnten nicht geladen werden.',
              ),
            );
          }

          final recordings = snapshot.data ?? [];

          if (recordings.isEmpty) {
            return const Center(
              child: Text('Noch keine Aufnahmen vorhanden.'),
            );
          }

          return ListView.builder(
            itemCount: recordings.length,
            itemBuilder: (context, index) {
              final recording = recordings[index];

              return ListTile(
                leading: const Icon(Icons.audiotrack),
                title: Text(
                  recording['filename']?.toString()
                      ?? 'Unbekannt',
                ),
                subtitle: Text(
                  recording['status'] == 'uploaded'
                      ? 'Hochgeladen'
                      : recording['status']?.toString()
                          ?? 'Unbekannter Status',
                ),         
                trailing: recording['status'] == 'uploaded'
                    ? OutlinedButton(
                        onPressed: widget.analysisApi == null
                            ? null
                            : () => _startAnalysis(
                                  recording['id'].toString(),
                                ),
                        child: const Text('Analyse starten'),
                      )
                    : null,
              );
            },
          );
        },
      ),
    );
  }
}
