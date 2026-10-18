
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';

import 'screens/recordings_screen.dart';
import 'services/recordings_api.dart';

void main() {
  runApp(const EcoSenseApp());
}

class EcoSenseApp extends StatefulWidget {
  const EcoSenseApp({super.key});

  @override
  State<EcoSenseApp> createState() => _EcoSenseAppState();
}

class _EcoSenseAppState extends State<EcoSenseApp> {
  late final http.Client _client;
  late final RecordingsApi _api;

  @override
  void initState() {
    super.initState();

    _client = http.Client();
    _api = RecordingsApi(client: _client);
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  // Öffnet den nativen Windows-Dateidialog
  Future<({String filename, List<int> bytes})?>
      _pickAudioFile() async {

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
    return (
      filename: file.name,
      bytes: bytes,
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Silvanus',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.green,
        ),
        useMaterial3: true,
      ),

      home: RecordingsScreen(
        api: _api,
        pickAudioFile: _pickAudioFile,
      ),
    );
  }
}
