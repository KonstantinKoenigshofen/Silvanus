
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


}


