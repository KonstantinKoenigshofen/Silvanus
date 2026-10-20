
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/services/analysis_api.dart';

void main() {
  test(
    'startAnalysis sends POST request and accepts HTTP 202',
    () async {
      // Arrange: HTTP-Anfrage abfangen
      http.Request? capturedRequest;

      final client = MockClient((request) async {
        capturedRequest = request;

        return http.Response(
          jsonEncode({
            'recording_id': 'recording-123',
            'status': 'queued',
          }),
          202,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      try {
        // Act: Analyse anfordern
        await api.startAnalysis('recording-123');

        // Assert 1: Anfrage wurde gesendet
        expect(capturedRequest, isNotNull);

        // Assert 2: Richtige HTTP-Methode
        expect(capturedRequest!.method, 'POST');

        // Assert 3: Richtige URL
        expect(
          capturedRequest!.url.toString(),
          'http://localhost:8000/'
          'recordings/recording-123/analyze',
        );

        // Assert 4: Richtiger JSON-Body
        expect(
          jsonDecode(capturedRequest!.body),
          {'reanalyze': false},
        );

        // Assert 5: JSON-Header vorhanden
        expect(
          capturedRequest!.headers['content-type'],
          contains('application/json'),
        );
      } finally {
        client.close();
      }
    },
  );

  
  test(
    'startAnalysis sends reanalyze true for repeated analysis',
    () async {
      // Arrange: Anfrage abfangen
      http.Request? capturedRequest;

      final client = MockClient((request) async {
        capturedRequest = request;

        return http.Response(
          jsonEncode({
            'recording_id': 'recording-123',
            'status': 'queued',
          }),
          202,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      try {
        // Act: Reanalyse anfordern
        await api.startAnalysis(
          'recording-123',
          reanalyze: true,
        );

        // Assert: POST an den richtigen Endpunkt
        expect(capturedRequest, isNotNull);
        expect(capturedRequest!.method, 'POST');

        expect(
          capturedRequest!.url.path,
          '/recordings/recording-123/analyze',
        );

        // Entscheidend: Reanalyse-Flag muss true sein
        expect(
          jsonDecode(capturedRequest!.body),
          {'reanalyze': true},
        );
      } finally {
        client.close();
      }
    },
  );

    
  test(
    'startAnalysis throws AnalysisApiException on HTTP 409',
    () async {
      // Arrange: FastAPI lehnt einen doppelten Auftrag ab
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'detail': 'Analyseauftrag bereits eingereiht',
          }),
          409,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      try {
        // Act + Assert:
        // Der Aufruf muss eine typisierte Exception werfen
        await expectLater(
          api.startAnalysis('recording-123'),
          throwsA(
            isA<AnalysisApiException>()
                .having(
                  (error) => error.statusCode,
                  'statusCode',
                  409,
                )
                .having(
                  (error) => error.message,
                  'message',
                  'Analyseauftrag bereits eingereiht',
                ),
          ),
        );
      } finally {
        client.close();
      }
    },
  );



  test(
    'startAnalysis throws AnalysisApiException on HTTP 503',
    () async {
      // Arrange: Backend-Warteschlange ist nicht verfügbar
      final client = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'detail': 'Analysewarteschlange nicht verfügbar',
          }),
          503,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      try {
        // Act + Assert
        await expectLater(
          api.startAnalysis('recording-123'),
          throwsA(
            isA<AnalysisApiException>()
                .having(
                  (error) => error.statusCode,
                  'statusCode',
                  503,
                )
                .having(
                  (error) => error.message,
                  'message',
                  'Analysewarteschlange nicht verfügbar',
                ),
          ),
        );
      } finally {
        client.close();
      }
    },
  );

    
  test(
    'startAnalysis uses fallback message for invalid JSON',
    () async {
      // Arrange: Server liefert keine gültige JSON-Antwort
      final client = MockClient((request) async {
        return http.Response(
          'Service Unavailable',
          503,
          headers: {
            'content-type': 'text/plain',
          },
        );
      });

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      try {
        // Act + Assert
        await expectLater(
          api.startAnalysis('recording-123'),
          throwsA(
            isA<AnalysisApiException>()
                .having(
                  (error) => error.statusCode,
                  'statusCode',
                  503,
                )
                .having(
                  (error) => error.message,
                  'message',
                  'Analyseauftrag fehlgeschlagen (HTTP 503)',
                ),
          ),
        );
      } finally {
        client.close();
      }
    },
  );


  test(
    'getDetections retrieves saved BirdNET results',
    () async {
      // Arrange: Simulierte Backend-Antwort
      http.Request? capturedRequest;

      final expectedResults = {
        'recording_id': '123',
        'status': 'done',
        'last_successful_analysis_at':
            '2026-10-20T17:16:59+00:00',
        'results_state': 'current',
        'detections': [
          {
            'species_name':
                'Turdus merula_Eurasian Blackbird',
            'start_seconds': 0.0,
            'end_seconds': 3.0,
            'confidence': 0.830486,
          },
        ],
      };

      final client = MockClient((request) async {
        capturedRequest = request;

        return http.Response(
          jsonEncode(expectedResults),
          200,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      addTearDown(client.close);

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act: Analyseergebnisse abrufen
      final results = await api.getDetections('123');

      // Assert: Korrekter HTTP-Aufruf
      expect(capturedRequest!.method, 'GET');

      expect(
        capturedRequest!.url.path,
        '/recordings/123/detections',
      );

      // Assert: Vollständige Ergebnisse erhalten
      expect(results, expectedResults);

      expect(results['status'], 'done');
      expect(results['results_state'], 'current');

      final detections = results['detections'] as List;

      expect(detections, hasLength(1));
      expect(
        detections.first['species_name'],
        'Turdus merula_Eurasian Blackbird',
      );
    },
  );


  test(
    'getDetections returns backend error details on HTTP 404',
    () async {
      // Arrange: Aufnahme existiert nicht
      final client = MockClient((request) async {
        expect(request.method, 'GET');

        expect(
          request.url.path,
          '/recordings/123/detections',
        );

        return http.Response(
          jsonEncode({
            'detail': 'Aufnahme nicht gefunden',
          }),
          404,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      addTearDown(client.close);

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act + Assert
      await expectLater(
        api.getDetections('123'),
        throwsA(
          isA<AnalysisApiException>()
              .having(
                (error) => error.statusCode,
                'statusCode',
                404,
              )
              .having(
                (error) => error.message,
                'message',
                'Aufnahme nicht gefunden',
              ),
        ),
      );
    },
  );


  test(
    'startAnalysis gibt die analysis_attempt_id zurück',
    () async {
      // Arrange: Backend nimmt einen Auftrag an
      // und liefert dessen eindeutige Kennung.
      final client = MockClient((request) async {
        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

        expect(
          jsonDecode(request.body),
          {'reanalyze': false},
        );

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
            'analysis_attempt_id': 'attempt-2',
          }),
          202,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      addTearDown(client.close);

      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act & Assert:
      // Der Aufruf soll die Kennung zurückgeben.
      await expectLater(
        api.startAnalysis('123'),
        completion('attempt-2'),
      );
    },
  );


}


