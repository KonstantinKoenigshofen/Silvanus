
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/services/analysis_api.dart';

void main() {
  // ---------------------------------------------------------
  // Test 1: Aufnahmen aus der API anzeigen
  // ---------------------------------------------------------

  testWidgets(
    'shows recordings returned by the API',
    (WidgetTester tester) async {
      // Arrange: Simulierte API-Antwort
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
        );
      });

      addTearDown(mockClient.close);

      final api = RecordingsApi(client: mockClient);

      // Act: Bildschirm anzeigen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(api: api),
        ),
      );

      await tester.pumpAndSettle();

      // Assert: Aufnahme ist sichtbar
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );
    },
  );

  // ---------------------------------------------------------
  // Test 2: Analyse-Button für hochgeladene Aufnahme
  // ---------------------------------------------------------

  testWidgets(
    'zeigt Analyse starten für hochgeladene Aufnahmen',
    (WidgetTester tester) async {
      // Arrange: Simulierte API-Antwort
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
        );
      });

      addTearDown(mockClient.close);

      final api = RecordingsApi(client: mockClient);

      // Act: Bildschirm anzeigen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(api: api),
        ),
      );

      await tester.pumpAndSettle();

      // Assert: Aufnahme ist sichtbar
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );

      // Assert: Analyse-Button ist sichtbar
      expect(
        find.text('Analyse starten'),
        findsOneWidget,
      );
    },
  );

  // ---------------------------------------------------------
  // Test 3: Analyse-Button startet einen HTTP-Auftrag
  // NEU - unser RED-Test
  // ---------------------------------------------------------

  testWidgets(
    'startet Analyse beim Klick auf Analyse starten',
    (WidgetTester tester) async {
      // Arrange 1:
      // RecordingsApi liefert die hochgeladene Aufnahme.
      final recordingsClient = MockClient((request) async {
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
        );
      });

      addTearDown(recordingsClient.close);

      final recordingsApi = RecordingsApi(
        client: recordingsClient,
      );

      // Arrange 2:
      // AnalysisApi soll den POST-Request senden.
      // Wir speichern alle Analyse-Requests.
      final analysisRequests = <http.Request>[];

      final analysisClient = MockClient((request) async {
        analysisRequests.add(request);

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
          }),
          202,
          headers: {
            'content-type': 'application/json',
          },
        );
      });

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act 1: Bildschirm anzeigen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,

            // NEU:
            // AnalysisApi wird per Dependency Injection
            // an den Screen übergeben.
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Assert 1: Aufnahme ist sichtbar
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );

      // Assert 2: Analyse-Button finden
      final analyzeButton = find.widgetWithText(
        OutlinedButton,
        'Analyse starten',
      );

      expect(
        analyzeButton,
        findsOneWidget,
      );

      // Act 2: Analyse-Button anklicken
      await tester.tap(analyzeButton);

      // Asynchrone HTTP-Antwort verarbeiten
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 300),
      );

      // Assert 3: Genau ein Analyseauftrag gesendet
      expect(
        analysisRequests,
        hasLength(1),
      );

      final request = analysisRequests.single;

      // Assert 4: Richtige HTTP-Methode
      expect(
        request.method,
        'POST',
      );

      // Assert 5: Richtige Aufnahme-ID und URL
      expect(
        request.url.path,
        '/recordings/123/analyze',
      );

      // Assert 6: Erstanalyse, keine Reanalyse
      expect(
        jsonDecode(request.body),
        {'reanalyze': false},
      );

      // Assert 7: Erfolgsrückmeldung sichtbar
      expect(
        find.text('Analyse eingereiht'),
        findsOneWidget,
      );
    },
  );


  testWidgets(
    'zeigt Fehlermeldung wenn Analyseauftrag abgelehnt wird',
    (WidgetTester tester) async {
      // Arrange 1: Aufnahme aus der RecordingsApi
      final recordingsClient = MockClient((request) async {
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
        );
      });

      addTearDown(recordingsClient.close);

      final recordingsApi = RecordingsApi(
        client: recordingsClient,
      );

      // Arrange 2: Backend lehnt Analyseauftrag ab
      var analysisRequestCount = 0;

      final analysisClient = MockClient((request) async {
        analysisRequestCount++;

        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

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

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act 1: Screen anzeigen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Act 2: Analyse starten
      await tester.tap(
        find.widgetWithText(
          OutlinedButton,
          'Analyse starten',
        ),
      );

      await tester.pumpAndSettle();

      // Assert 1: Genau ein HTTP-Aufruf
      expect(analysisRequestCount, 1);

      // Assert 2: Backend-Fehlermeldung sichtbar
      expect(
        find.text('Analyseauftrag bereits eingereiht'),
        findsOneWidget,
      );

      // Assert 3: Keine falsche Erfolgsmeldung
      expect(
        find.text('Analyse eingereiht'),
        findsNothing,
      );
    },
  );



}
