import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';

import 'screens/recordings_screen.dart';
import 'services/recordings_api.dart';
import 'services/analysis_api.dart';
import 'services/chat_api.dart';
import 'theme/silvanus_theme.dart';

void main() {
  runApp(const SilvanusApp());
}

class SilvanusApp extends StatefulWidget {
  const SilvanusApp({super.key});

  @override
  State<SilvanusApp> createState() => _SilvanusAppState();
}

class _SilvanusAppState extends State<SilvanusApp> {
  late final http.Client _client;

  late final RecordingsApi _api;

  // NEU: API zum Starten von BirdNET-Analysen
  late final AnalysisApi _analysisApi;
  late final ChatApi _chatApi;

  @override
  void initState() {
    super.initState();

    // Gemeinsamer HTTP-Client für die APIs
    _client = http.Client();

    // Bestehende API für Aufnahmen und Uploads
    _api = RecordingsApi(client: _client);

    // NEU: Analyse-API initialisieren
    _analysisApi = AnalysisApi(
      client: _client,
      baseUrl: Uri.parse('http://127.0.0.1:8000'),
    );
    _chatApi = ChatApi(
      client: _client,
      baseUrl: Uri.parse('http://127.0.0.1:8000'),
    );
  }

  @override
  void dispose() {
    // Gemeinsamen HTTP-Client sauber schließen
    _client.close();
    super.dispose();
  }

  // Öffnet den nativen Windows-Dateidialog
  Future<({String filename, List<int> bytes})?> _pickAudioFile() async {
    // 1. Datei auswählen
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['wav'],
    );

    // Nutzer hat den Dialog abgebrochen
    if (file == null) {
      return null;
    }

    // 2. Dateigröße prüfen
    const maxBytes = 50 * 1024 * 1024;

    final fileSize = await file.length();

    if (fileSize != null && fileSize > maxBytes) {
      throw const RecordingTooLargeException();
    }

    // 3. Dateiinhalt lesen
    final bytes = await file.readAsBytes();

    // Sicherheitshalber erneut prüfen
    if (bytes.length > maxBytes) {
      throw const RecordingTooLargeException();
    }

    // 4. Datei an unseren Screen zurückgeben
    return (filename: file.name, bytes: bytes);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Silvanus',
      debugShowCheckedModeBanner: false,
      theme: SilvanusTheme.light,

      home: RecordingsScreen(
        api: _api,

        // NEU: Analyse-API an den Screen übergeben
        analysisApi: _analysisApi,
        chatApi: _chatApi,

        // Bestehende Dateiauswahl beibehalten
        pickAudioFile: _pickAudioFile,
      ),
    );
  }
}
