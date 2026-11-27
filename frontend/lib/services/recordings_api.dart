// Kapselt die HTTP-Aufrufe für Upload und Verwaltung von Aufnahmen.

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/recording.dart';
import 'api_request.dart';

/// Kennzeichnet einen Upload, den das Backend wegen der Dateigröße ablehnt.
class RecordingTooLargeException implements Exception {
  /// Kennzeichnet eine ausgewählte Datei als zu groß für den Upload.
  const RecordingTooLargeException();
}

/// Meldet einen fehlgeschlagenen Versuch, Aufnahmezeit oder Ort zu speichern.
class RecordingContextException implements Exception {
  final String message;
  /// Übernimmt die Fehlermeldung zum Speichern von Ort oder Aufnahmezeit.
  const RecordingContextException(this.message);
}

/// Meldet eine fehlgeschlagene Löschanfrage mit HTTP-Status und lesbarem Grund.
class RecordingDeleteException implements Exception {
  final int statusCode;
  final String message;

  /// Übernimmt Statuscode und Meldung eines fehlgeschlagenen Löschaufrufs.
  const RecordingDeleteException({
    required this.statusCode,
    required this.message,
  });

  /// Formatiert den Löschfehler mit seinem Statuscode als Text.
  @override
  String toString() => 'RecordingDeleteException($statusCode): $message';
}

/// Übersetzt Lese- und Schreibaktionen für Aufnahmen in HTTP-Anfragen an das
/// Backend.
class RecordingsApi {
  final http.Client client;
  final Duration requestTimeout;
  final Duration uploadTimeout;

  /// Richtet Client und Zeitlimits für Aufnahmenverwaltung und Dateiübertragung ein.
  RecordingsApi({
    required this.client,
    this.requestTimeout = const Duration(seconds: 10),
    this.uploadTimeout = const Duration(seconds: 60),
  });

  /// Lädt die Liste vom Backend und wandelt jede Zeile in eine Aufnahme um.
  Future<List<Recording>> getRecordings() async {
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

    final data = jsonDecode(response.body);
    if (data is! List) {
      throw const FormatException(
        'Für die Aufnahmenliste wird ein JSON-Array erwartet.',
      );
    }
    // Hier endet die Verarbeitung von rohem JSON. Der Controller erhält eine Liste
    // aus Recording-Objekten und kann direkt mit deren Feldern arbeiten.
    return data.map((item) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Eine Aufnahme muss ein JSON-Objekt sein.');
      }
      return Recording.fromJson(item);
    }).toList();
  }

  /// Sendet die geänderten Felder für Ort und Aufnahmezeit an die vorhandene Aufnahme.
  Future<void> updateRecordingContext(
    String recordingId,
    Map<String, String?> changes,
  ) async {
    final response = await sendApiRequest(
      client: client,
      buildRequest: (abortTrigger) =>
          http.AbortableRequest(
              'PATCH',
              Uri.parse(
                'http://127.0.0.1:8000/recordings/${Uri.encodeComponent(recordingId)}',
              ),
              abortTrigger: abortTrigger,
            )
            ..headers['content-type'] = 'application/json; charset=utf-8'
            ..body = jsonEncode(changes),
      timeout: requestTimeout,
      timeoutMessage:
          'Zeitüberschreitung beim Speichern der Aufnahmedaten. Bitte erneut versuchen.',
    );
    if (response.statusCode == 204) return;
    throw RecordingContextException(switch (response.statusCode) {
      404 => 'Die Aufnahme wurde inzwischen gelöscht.',
      422 =>
        'Bitte prüfe Datum, Uhrzeit und UTC-Versatz sowie die Länge des Standorts (maximal 200 Zeichen).',
      _ => 'Speichern fehlgeschlagen (HTTP ${response.statusCode}).',
    });
  }

  /// Fordert die Löschung an und behandelt eine bereits fehlende Aufnahme als erledigt.
  Future<void> deleteRecording(String recordingId) async {
    final response = await sendApiRequest(
      client: client,
      buildRequest: (abortTrigger) => http.AbortableRequest(
        'DELETE',
        Uri.parse(
          'http://127.0.0.1:8000/recordings/'
          '${Uri.encodeComponent(recordingId)}',
        ),
        abortTrigger: abortTrigger,
      ),
      timeout: requestTimeout,
      timeoutMessage:
          'Zeitüberschreitung beim Löschen. '
          'Die Aufnahme könnte bereits gelöscht sein. '
          'Die Liste wird aktualisiert.',
    );

    // Eine anderweitig bereits entfernte Aufnahme bleibt ebenfalls entfernt.
    if (response.statusCode == 204 || response.statusCode == 404) return;

    throw RecordingDeleteException(
      statusCode: response.statusCode,
      message: _readDeleteErrorMessage(response),
    );
  }

  /// Liest den Grund für eine abgelehnte Löschung oder liefert eine verständliche
  /// Ersatzmeldung.
  String _readDeleteErrorMessage(http.Response response) {
    try {
      final data = jsonDecode(response.body);
      if (data is Map<String, dynamic>) {
        final detail = data['detail'];
        if (detail is String && detail.trim().isNotEmpty) return detail;
      }
    } on FormatException {
      // Beispielsweise eine HTML-Antwort eines vorgeschalteten Servers.
    }
    return 'Löschen fehlgeschlagen (HTTP ${response.statusCode}).';
  }

  /// Sendet die WAV-Datei als Formularfeld und liest die Bestätigung des Backends.
  Future<RecordingUploadResult> uploadRecording({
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
        // FastAPI erwartet beim Upload ein Formularfeld namens file. Es enthält die
        // WAV-Bytes und den ursprünglichen Dateinamen.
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

    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic>) {
      throw const FormatException(
        'Für die Uploadantwort wird ein JSON-Objekt erwartet.',
      );
    }
    return RecordingUploadResult.fromJson(data);
  }
}
