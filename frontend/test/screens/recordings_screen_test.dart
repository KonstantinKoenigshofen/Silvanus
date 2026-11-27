// Prüft Aufnahmenliste, Analyseaktionen und Ergebnisdialog im Zusammenspiel mit
// simulierten APIs.


import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/services/analysis_api.dart';

// Hier greifen View, Controller und API ineinander. Die simulierten Antworten
// lassen verschiedene Aufnahmestatus und ihre Auswirkungen auf die Bedienung durchspielen.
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



  testWidgets(
    'zeigt BirdNET-Ergebnisse einer analysierten Aufnahme',
    (WidgetTester tester) async {
      // Arrange 1: Eine bereits analysierte Aufnahme
      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': 'done',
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

      // Arrange 2: BirdNET-Ergebnisse simulieren
      var detectionRequests = 0;

      final analysisClient = MockClient((request) async {
        detectionRequests++;

        expect(request.method, 'GET');
        expect(
          request.url.path,
          '/recordings/123/detections',
        );

        return http.Response(
          jsonEncode({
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
          }),
          200,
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

      // Act 1: Screen öffnen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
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

      // Assert 2: Button für Ergebnisse ist sichtbar
      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      // Act 2: Ergebnisse abrufen
      await tester.tap(
        find.text('Ergebnisse anzeigen'),
      );

      await tester.pumpAndSettle();

      // Assert 3: Genau ein Ergebnisabruf
      expect(detectionRequests, 1);

      // Assert 4: Erkannte Vogelart wird angezeigt
      expect(
        find.text('Turdus merula_Eurasian Blackbird'),
        findsOneWidget,
      );

      // Assert 5: Confidence wird als Prozentwert angezeigt
      expect(
        find.text('83,05 %'),
        findsOneWidget,
      );

      // Assert 6: Zeitsegment wird angezeigt
      expect(
        find.text('0,00–3,00 s'),
        findsOneWidget,
      );
    },
  );


  testWidgets(
    'zeigt frühere Ergebnisse nach fehlgeschlagener Reanalyse',
    (WidgetTester tester) async {
      // Arrange 1:
      // Die letzte Analyse ist fehlgeschlagen.
      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': 'failed',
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
      // Das Backend liefert Ergebnisse einer
      // früheren erfolgreichen Analyse.
      var detectionRequests = 0;

      final analysisClient = MockClient((request) async {
        detectionRequests++;

        expect(request.method, 'GET');
        expect(
          request.url.path,
          '/recordings/123/detections',
        );

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'failed',
            'last_successful_analysis_at':
                '2026-10-19T12:00:00+00:00',
            'results_state': 'previous',
            'detections': [
              {
                'species_name':
                    'Turdus merula_Eurasian Blackbird',
                'start_seconds': 0.0,
                'end_seconds': 3.0,
                'confidence': 0.830486,
              },
            ],
          }),
          200,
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

      // Act 1: Screen öffnen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Assert 1: Fehlgeschlagene Aufnahme ist sichtbar
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );

      // Assert 2: Frühere Ergebnisse sind abrufbar
      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      // Act 2: Ergebnisdialog öffnen
      await tester.tap(
        find.text('Ergebnisse anzeigen'),
      );

      await tester.pumpAndSettle();

      // Assert 3: Ergebnis-API wurde aufgerufen
      expect(detectionRequests, 1);

      // Assert 4: Alte Vogelart bleibt sichtbar
      expect(
        find.text('Turdus merula_Eurasian Blackbird'),
        findsOneWidget,
      );

      // Assert 5: Deutlicher Hinweis auf ältere Ergebnisse
      expect(
        find.text('Ergebnisse einer früheren Analyse'),
        findsOneWidget,
      );

      // Assert 6: Confidence bleibt sichtbar
      expect(
        find.text('83,05 %'),
        findsOneWidget,
      );
    },
  );


  testWidgets(
    'aktualisiert den Analysestatus automatisch',
    (WidgetTester tester) async {
      // Arrange: Das Backend liefert bei jedem
      // Listenabruf einen fortschreitenden Status.
      var listRequests = 0;

      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        listRequests++;

        final status = switch (listRequests) {
          1 => 'uploaded',
          2 => 'processing',
          _ => 'done',
        };

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': status,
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

      // Analyse-API simulieren:
      // Der Auftrag wird sofort angenommen.
      var analysisRequests = 0;

      final analysisClient = MockClient((request) async {
        analysisRequests++;

        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
          }),
          202,
        );
      });

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act 1: Screen öffnen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Anfangsstatus: uploaded
      expect(
        find.text('Analyse starten'),
        findsOneWidget,
      );

      expect(listRequests, 1);

      // Act 2: Analyse starten
      await tester.tap(
        find.text('Analyse starten'),
      );

      await tester.pump();

      expect(analysisRequests, 1);

      // Zeit kontrolliert voranschreiten lassen.
      // Keine echten Wartezeiten im Test!
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      // Assert: Flutter hat den Status erneut abgefragt
      expect(
        listRequests,
        greaterThanOrEqualTo(3),
      );

      // Der Backendstatus ist inzwischen done.
      // Der Ergebnis-Button muss automatisch erscheinen.
      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      expect(
        find.text('Analyse starten'),
        findsNothing,
      );
    },
  );


  testWidgets(
    'setzt Polling nach einem Netzwerkfehler fort',
    (WidgetTester tester) async {
      // Arrange:
      // 1. Listenabruf: uploaded
      // 2. Listenabruf: Netzwerkfehler
      // 3. Listenabruf: done
      var listRequests = 0;

      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        listRequests++;

        if (listRequests == 2) {
          throw http.ClientException(
            'Backend vorübergehend nicht erreichbar',
          );
        }

        final status =
            listRequests == 1 ? 'uploaded' : 'done';

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': status,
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

      // Analyseauftrag wird erfolgreich angenommen.
      final analysisClient = MockClient((request) async {
        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
          }),
          202,
        );
      });

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Anfangs ist die Aufnahme noch nicht analysiert.
      expect(
        find.text('Analyse starten'),
        findsOneWidget,
      );

      expect(listRequests, 1);

      // Analyse starten.
      await tester.tap(
        find.text('Analyse starten'),
      );

      await tester.pump();

      // Erster Polling-Versuch:
      // Das Backend ist vorübergehend nicht erreichbar.
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      expect(listRequests, 2);

      // Die Oberfläche darf nicht abstürzen.
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );

      // Zweiter Polling-Versuch:
      // Das Backend ist wieder erreichbar und meldet done.
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      expect(listRequests, 3);

      // Trotz des vorherigen Fehlers wurden
      // die Ergebnisse automatisch verfügbar.
      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      expect(
        find.text('Analyse starten'),
        findsNothing,
      );
    },
  );


  testWidgets(
    'wiederholt eine fehlgeschlagene Analyse mit reanalyze true',
    (WidgetTester tester) async {
      // Arrange: Eine Aufnahme mit fehlgeschlagener Analyse.
      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': 'failed',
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

      // Arrange: Analyse-API überprüft den POST-Body
      var analysisRequests = 0;

      final analysisClient = MockClient((request) async {
        analysisRequests++;

        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

        final body = jsonDecode(request.body)
            as Map<String, dynamic>;

        // Wichtig: Bei einer Reanalyse MUSS
        // reanalyze auf true gesetzt sein.
        expect(body['reanalyze'], isTrue);

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
          }),
          202,
        );
      });

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act: Aufnahmeliste öffnen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Assert: Vorhandene Ergebnisse bleiben zugänglich
      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      // Assert: Neuer Reanalyse-Button
      expect(
        find.text('Analyse wiederholen'),
        findsOneWidget,
      );

      // Act: Reanalyse auslösen
      await tester.tap(
        find.text('Analyse wiederholen'),
      );

      await tester.pump();

      // Assert: Genau ein Reanalyseauftrag
      expect(analysisRequests, 1);

      // Screen schließen, damit ein späterer
      // Polling-Timer sauber beendet wird.
      await tester.pumpWidget(
        const SizedBox(),
      );
    },
  );


  testWidgets(
    'Legacy-Wiederholung ignoriert den alten failed-Status',
    (WidgetTester tester) async {
      // Arrange:
      // Das Backend liefert nacheinander:
      // failed (alt), failed (alt), processing, done (neu).
      var listRequests = 0;

      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        listRequests++;

        final status = switch (listRequests) {
          1 => 'failed',
          2 => 'failed',
          3 => 'processing',
          _ => 'done',
        };

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': status,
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

      // Reanalyseauftrag simulieren.
      var analysisRequests = 0;

      final analysisClient = MockClient((request) async {
        analysisRequests++;

        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

        final body =
            jsonDecode(request.body) as Map<String, dynamic>;

        expect(body['reanalyze'], isTrue);

        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
          }),
          202,
        );
      });

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      // Act 1: Screen öffnen.
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(listRequests, 1);

      // Der alte Versuch ist fehlgeschlagen.
      expect(
        find.text('Analyse wiederholen'),
        findsOneWidget,
      );

      // Act 2: Reanalyse starten.
      await tester.tap(
        find.text('Analyse wiederholen'),
      );

      await tester.pump();

      expect(analysisRequests, 1);

      // Erste Polling-Abfrage nach 2 Sekunden:
      // Die Legacy-Antwort liefert noch failed (alt).
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      expect(listRequests, 2);

      // Zweite Abfrage:
      // Jetzt meldet das Backend processing.
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      // Das Polling darf beim alten failed
      // NICHT aufgehört haben!
      expect(listRequests, 3);

      // Dritte Abfrage:
      // Die neue Analyse ist abgeschlossen.
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      expect(listRequests, 4);

      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      // Der Timer soll nach Abschluss stoppen.
      await tester.pump(
        const Duration(seconds: 2),
      );
      await tester.pump();

      expect(listRequests, 4);

      // Screen sauber schließen.
      await tester.pumpWidget(
        const SizedBox(),
      );
    },
  );



  testWidgets(
    'beendet Wiederholungs-Polling auch ohne processing-Status',
    (WidgetTester tester) async {
      var listRequests = 0;

      final recordingsClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        listRequests++;

        // Die erste Analyse ist fehlgeschlagen.
        // Beim zweiten Abruf wartet die neue Analyse noch;
        // der alte Abschluss bleibt dabei als Metadatum erhalten.
        //
        // Ab dem dritten Abruf ist der NEUE
        // Analyseversuch fertig.
        final completedAttemptId = listRequests <= 2
            ? 'attempt-1'
            : 'attempt-2';

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': listRequests == 1 ? 'failed' : listRequests == 2 ? 'queued' : 'done',
              'current_analysis_attempt_id':
                  listRequests == 2 ? 'attempt-2' : null,
              'uploaded_at': '2026-10-18T12:00:00Z',
              'last_completed_analysis_attempt_id':
                  completedAttemptId,
            },
          ]),
          200,
        );
      });

      addTearDown(recordingsClient.close);

      final recordingsApi = RecordingsApi(
        client: recordingsClient,
      );

      final analysisClient = MockClient((request) async {
        expect(request.method, 'POST');
        expect(
          request.url.path,
          '/recordings/123/analyze',
        );

        final body =
            jsonDecode(request.body) as Map<String, dynamic>;

        expect(body['reanalyze'], isTrue);

        // Künftiger Backend-Vertrag:
        // Jeder Analyseauftrag erhält eine eigene ID.
        return http.Response(
          jsonEncode({
            'recording_id': '123',
            'status': 'queued',
            'analysis_attempt_id': 'attempt-2',
          }),
          202,
        );
      });

      addTearDown(analysisClient.close);

      final analysisApi = AnalysisApi(
        client: analysisClient,
        baseUrl: Uri.parse('http://localhost:8000'),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: recordingsApi,
            analysisApi: analysisApi,
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(listRequests, 1);

      // Reanalyse starten.
      await tester.tap(
        find.text('Analyse wiederholen'),
      );

      await tester.pump();

      // 1. Polling: neuer Auftrag queued, mit Abschlusskennung der alten Analyse.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();

      expect(listRequests, 2);

      // 2. Polling: die neue Analyse ist fertig.
      // "processing" wurde nie beobachtet.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();

      expect(listRequests, 3);

      expect(
        find.text('Ergebnisse anzeigen'),
        findsOneWidget,
      );

      // 3. Intervall:
      // Der Timer muss jetzt gestoppt sein.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();

      expect(
        listRequests,
        3,
        reason:
            'Polling muss nach Abschluss des neuen '
            'Analyseversuchs stoppen.',
      );

      await tester.pumpWidget(const SizedBox());
    },
  );



}
