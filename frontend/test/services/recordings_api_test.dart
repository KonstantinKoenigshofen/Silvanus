// Prüft, wie der HTTP-Client die Aufnahmenliste abruft und in Dart-Objekte
// umwandelt.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/models/recording.dart';

// Die simulierte HTTP-Antwort enthält die JSON-Liste des Backends. Das Ergebnis
// des Aufrufs zeigt, wie daraus Recording-Objekte für den Controller entstehen.
void main() {
  test('getRecordings returns recordings from the API', () async {
    // Arrange: Simulierte Backend-Antwort
    final mockClient = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/recordings');

      return http.Response(
        jsonEncode([
          {
            'id': '123',
            'filename': 'forest.wav',
            'status': 'uploaded',
            'uploaded_at': '2026-10-18T12:00:00Z',
          },
        ]),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final api = RecordingsApi(client: mockClient);

    // Act
    final recordings = await api.getRecordings();

    // Assert
    expect(recordings.length, 1);
    expect(recordings.first.filename, 'forest.wav');
    expect(recordings.first.status, RecordingStatus.uploaded);

    mockClient.close();
  });
}
