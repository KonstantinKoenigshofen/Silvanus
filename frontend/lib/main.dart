// Startet Silvanus und richtet die gemeinsamen API-Dienste und die
// WAV-Dateiauswahl ein.

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';

import 'screens/recordings_screen.dart';
import 'services/recordings_api.dart';
import 'services/analysis_api.dart';
import 'services/chat_api.dart';
import 'theme/silvanus_theme.dart';

// Flutter beginnt hier. SilvanusApp baut den gemeinsamen HTTP-Client auf und
// übergibt den Ansichten die Dienste für Aufnahmen, Analysen und Chat.
void main() {
  runApp(const SilvanusApp());
}

/// Wurzel-Widget der Desktop-App, das Theme und Hauptansicht einbindet.
class SilvanusApp extends StatefulWidget {
  /// Erstellt das oberste Widget der Silvanus-App.
  const SilvanusApp({super.key});

  /// Erzeugt den Zustand, der den gemeinsamen HTTP-Client während der App-Laufzeit verwaltet.
  @override
  State<SilvanusApp> createState() => _SilvanusAppState();
}

/// Verwaltet den gemeinsamen HTTP-Client und die API-Dienste über die
/// App-Laufzeit.
class _SilvanusAppState extends State<SilvanusApp> {
  late final http.Client _client;

  late final RecordingsApi _api;

  // AnalysisApi bündelt die Aufrufe zum Starten einer Analyse und zum Lesen der Treffer.
  late final AnalysisApi _analysisApi;
  late final ChatApi _chatApi;

  /// Richtet den HTTP-Client und die drei Backend-Dienste beim Start der Oberfläche ein.
  @override
  void initState() {
    super.initState();

    // initState läuft beim Anlegen dieses Zustands einmal. Auch wenn Flutter die
    // Oberfläche neu zeichnet, verwenden die drei Dienste denselben Client.
    _client = http.Client();

    // Über RecordingsApi lädt die Datenansicht ihre Liste und sendet WAV-Dateien.
    _api = RecordingsApi(client: _client);

    // 127.0.0.1 verweist auf das FastAPI-Backend auf demselben Rechner.
    _analysisApi = AnalysisApi(
      client: _client,
      baseUrl: Uri.parse('http://127.0.0.1:8000'),
    );
    _chatApi = ChatApi(
      client: _client,
      baseUrl: Uri.parse('http://127.0.0.1:8000'),
    );
  }

  /// Schließt den gemeinsamen HTTP-Client, wenn die App-Oberfläche abgebaut wird.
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

    // Die Größenangabe des Dateidialogs kann fehlen. Jetzt ist die tatsächliche Anzahl Bytes bekannt.
    if (bytes.length > maxBytes) {
      throw const RecordingTooLargeException();
    }

    // 4. Datei an unseren Screen zurückgeben
    return (filename: file.name, bytes: bytes);
  }

  /// Baut die Material-App mit ihrem Theme und dem Startbildschirm für Daten und Chat auf.
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Silvanus',
      debugShowCheckedModeBanner: false,
      theme: SilvanusTheme.light,

      home: RecordingsScreen(
        api: _api,

        // Der Screen reicht diesen Dienst an die Datenansicht und ihren Controller weiter.
        analysisApi: _analysisApi,
        chatApi: _chatApi,

        // Der Controller kann die Dateiauswahl über diese Funktion anstoßen.
        pickAudioFile: _pickAudioFile,
      ),
    );
  }
}
