
import 'dart:convert';

import 'package:http/http.dart' as http;



class RecordingTooLargeException implements Exception {
  const RecordingTooLargeException();
}


class RecordingsApi {
  final http.Client client;

  RecordingsApi({required this.client});

  Future<List<Map<String, dynamic>>> getRecordings() async {
    final response = await client.get(
      Uri.parse('http://127.0.0.1:8000/recordings'),
    );

    if (response.statusCode != 200) {
      throw Exception(
        'Aufnahmen konnten nicht geladen werden: '
        'HTTP ${response.statusCode}',
      );
    }

    final data = jsonDecode(response.body) as List<dynamic>;

    return data
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  

Future<Map<String, dynamic>> uploadRecording({
  required String filename,
  required List<int> bytes,
}) async {
  // 1. Multipart-Anfrage erstellen
  final request = http.MultipartRequest(
    'POST',
    Uri.parse('http://127.0.0.1:8000/recordings'),
  );

  // 2. Audiodatei zur Anfrage hinzufügen
  request.files.add(
    http.MultipartFile.fromBytes(
      'file',
      bytes,
      filename: filename,
    ),
  );

  // 3. Anfrage über unseren HTTP-Client senden
  final streamedResponse = await client.send(request);

  // 4. Antwort vollständig einlesen
  final response = await http.Response.fromStream(
    streamedResponse,
  );

  // 5. HTTP-Status überprüfen
  if (response.statusCode == 413) {
    throw const RecordingTooLargeException();
  }

  if (response.statusCode != 201) {
    throw Exception(
      'Upload fehlgeschlagen: HTTP ${response.statusCode}',
    );
  }


  // 6. JSON-Antwort zurückgeben
  return Map<String, dynamic>.from(
    jsonDecode(response.body) as Map,
  );
}

}


