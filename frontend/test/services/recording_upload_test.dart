// Prüft, wie der HTTP-Client eine WAV-Datei als Upload an das Backend sendet.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/models/recording.dart';

// Die Prüfung schaut in den gesendeten Multipart-Request. Dadurch lässt sich
// nachvollziehen, wie Dateiname und WAV-Bytes das Formularfeld des Backends erreichen.
void main() {
  test('uploadRecording sends WAV file to backend', () async {
    // Arrange: Backend simulieren
    final mockClient = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/recordings');

      // Prüfen, ob Multipart verwendet wird
      expect(
        request.headers['content-type'],
        startsWith('multipart/form-data'),
      );

      // Prüfen, ob die Datei korrekt übertragen wird
      expect(request.body, contains('name="file"'));
      expect(request.body, contains('filename="forest.wav"'));
      expect(request.body, contains('TEST_AUDIO_CONTENT'));

      return http.Response(
        jsonEncode({'id': 'recording-123', 'status': 'uploaded'}),
        201,
      );
    });

    addTearDown(mockClient.close);

    final api = RecordingsApi(client: mockClient);

    // Act: Datei hochladen
    final result = await api.uploadRecording(
      filename: 'forest.wav',
      bytes: utf8.encode('TEST_AUDIO_CONTENT'),
    );

    // Assert: Backend-Antwort überprüfen
    expect(result.id, 'recording-123');
    expect(result.status, RecordingStatus.uploaded);
  });
}
