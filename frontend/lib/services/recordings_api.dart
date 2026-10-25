import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_request.dart';

class RecordingTooLargeException implements Exception {
  const RecordingTooLargeException();
}

class RecordingsApi {
  final http.Client client;
  final Duration requestTimeout;
  final Duration uploadTimeout;

  RecordingsApi({
    required this.client,
    this.requestTimeout = const Duration(seconds: 10),
    this.uploadTimeout = const Duration(seconds: 60),
  });

  Future<List<Map<String, dynamic>>> getRecordings() async {
    final response = await sendApiRequest(
      client: client,
      buildRequest: (abortTrigger) => http.AbortableRequest(
        'GET',
        Uri.parse('http://127.0.0.1:8000/recordings'),
        abortTrigger: abortTrigger,
      ),
      timeout: requestTimeout,
      timeoutMessage:
          'Zeitüberschreitung beim Laden der Aufnahmen. '
          'Bitte prüfe die Verbindung zum Backend.',
    );

    if (response.statusCode != 200) {
      throw Exception(
        'Aufnahmen konnten nicht geladen werden: HTTP ${response.statusCode}',
      );
    }

    final data = jsonDecode(response.body) as List<dynamic>;
    return data.map((item) => Map<String, dynamic>.from(item as Map)).toList();
  }

  Future<Map<String, dynamic>> uploadRecording({
    required String filename,
    required List<int> bytes,
  }) async {
    final response = await sendApiRequest(
      client: client,
      buildRequest: (abortTrigger) {
        final request = http.AbortableMultipartRequest(
          'POST',
          Uri.parse('http://127.0.0.1:8000/recordings'),
          abortTrigger: abortTrigger,
        );
        request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: filename),
        );
        return request;
      },
      timeout: uploadTimeout,
      timeoutMessage:
          'Zeitüberschreitung beim Upload. '
          'Die Aufnahme könnte bereits gespeichert sein. '
          'Prüfe die Aufnahmenliste, bevor du sie erneut hochlädst.',
    );

    if (response.statusCode == 413) {
      throw const RecordingTooLargeException();
    }
    if (response.statusCode != 201) {
      throw Exception('Upload fehlgeschlagen: HTTP ${response.statusCode}');
    }

    return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
  }
}


