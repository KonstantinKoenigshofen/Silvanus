// Prüft den Upload aus der Datenansicht einschließlich Dateiauswahl,
// Größenfehler und Listenabruf.


import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';

// Die Tests lösen den Upload über die sichtbare Oberfläche aus. An den Anfragen
// ist erkennbar, ob eine Datei übertragen und der Bestand anschließend neu geladen wurde.
void main() {
  testWidgets(
    'uploading a recording refreshes the list',
    (tester) async {
      // Arrange: Simuliertes Backend
      var uploaded = false;

      final mockClient = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/recordings') {
          return http.Response(
            jsonEncode(
              uploaded
                  ? [
                      {
                        'id': '123',
                        'filename': 'forest.wav',
                        'status': 'uploaded',
                      }
                    ]
                  : [],
            ),
            200,
          );
        }

        if (request.method == 'POST' &&
            request.url.path == '/recordings') {
          uploaded = true;

          return http.Response(
            jsonEncode({
              'id': '123',
              'status': 'uploaded',
            }),
            201,
          );
        }

        return http.Response('Not found', 404);
      });

      addTearDown(mockClient.close);

      final api = RecordingsApi(client: mockClient);

      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: api,

            // Simulierte Dateiauswahl
            pickAudioFile: () async => (
              filename: 'forest.wav',
              bytes: utf8.encode('TEST_AUDIO_CONTENT'),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Anfangs ist die Liste leer
      expect(
        find.text('Noch keine Aufnahmen vorhanden.'),
        findsOneWidget,
      );

      // Act: Upload-Button anklicken
      await tester.tap(
        find.text('Aufnahme hochladen'),
      );

      await tester.pumpAndSettle();

      // Assert: Aufnahme wurde hochgeladen
      expect(uploaded, isTrue);

      // Liste wurde automatisch aktualisiert
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'shows helpful error when file is too large',
    (tester) async {
      // Arrange: Backend simulieren
      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response('[]', 200);
        }

        if (request.method == 'POST') {
          return http.Response(
            '{"detail": "File too large"}',
            413,
          );
        }

        return http.Response('Not found', 404);
      });

      addTearDown(mockClient.close);

      final api = RecordingsApi(client: mockClient);

      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: api,
            pickAudioFile: () async => (
              filename: 'large.wav',
              bytes: utf8.encode('TEST_AUDIO_CONTENT'),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Act: Upload starten
      await tester.tap(
        find.text('Aufnahme hochladen'),
      );

      await tester.pumpAndSettle();

      // Assert: Verständliche Fehlermeldung
      expect(
        find.text(
          'Die Datei ist zu groß (maximal 50 MiB).',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'cancelling file selection does not start upload',
    (tester) async {
      // Arrange
      var uploadCount = 0;

      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response('[]', 200);
        }

        if (request.method == 'POST') {
          uploadCount++;
          return http.Response(
            '{"id": "123", "status": "uploaded"}',
            201,
          );
        }

        return http.Response('Not found', 404);
      });

      addTearDown(mockClient.close);

      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: RecordingsApi(client: mockClient),

            // Simuliert: Nutzer klickt auf Abbrechen
            pickAudioFile: () async => null,
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Act: Dateiauswahl öffnen und abbrechen
      await tester.tap(find.text('Aufnahme hochladen'));
      await tester.pumpAndSettle();

      // Assert: Kein Upload wurde gestartet
      expect(uploadCount, 0);

      // Die Liste bleibt leer
      expect(
        find.text('Noch keine Aufnahmen vorhanden.'),
        findsOneWidget,
      );

      // Keine Fehlermeldung
      expect(
        find.text('Upload fehlgeschlagen.'),
        findsNothing,
      );

      // Button ist weiterhin aktiviert
      final button = tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton),
      );

      expect(button.onPressed, isNotNull);
    },
  );
  
  testWidgets(
    'prevents duplicate uploads while uploading',
    (tester) async {
      // Arrange
      var uploadCount = 0;
      var uploadCompleted = false;

      // Damit kontrollieren wir, wann der Upload endet
      final uploadResponse = Completer<http.Response>();

      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode(
              uploadCompleted
                  ? [
                      {
                        'id': '123',
                        'filename': 'forest.wav',
                        'status': 'uploaded',
                      }
                    ]
                  : [],
            ),
            200,
          );
        }

        if (request.method == 'POST') {
          uploadCount++;

          // Auf unsere manuelle Freigabe warten
          final response = await uploadResponse.future;
          uploadCompleted = true;

          return response;
        }

        return http.Response('Not found', 404);
      });

      addTearDown(mockClient.close);

      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(
            api: RecordingsApi(client: mockClient),
            pickAudioFile: () async => (
              filename: 'forest.wav',
              bytes: utf8.encode('TEST_AUDIO_CONTENT'),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Act: Ersten Upload starten
      await tester.tap(find.text('Aufnahme hochladen'));
      await tester.pump();

      // Upload läuft noch
      expect(uploadCount, 1);

      expect(
        find.text('Wird hochgeladen...'),
        findsOneWidget,
      );

      // Button muss währenddessen deaktiviert sein
      final button = tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton),
      );

      expect(button.onPressed, isNull);

      // Erneuter Klick darf keinen Upload starten
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pump();

      expect(uploadCount, 1);

      // Jetzt simulieren wir eine erfolgreiche Antwort
      uploadResponse.complete(
        http.Response(
          '{"id": "123", "status": "uploaded"}',
          201,
        ),
      );

      await tester.pumpAndSettle();

      // Aufnahme erscheint in der Liste
      expect(find.text('forest.wav'), findsOneWidget);

      // Es gab insgesamt nur einen Upload
      expect(uploadCount, 1);

      // Button ist wieder aktiviert
      final buttonAfterUpload =
          tester.widget<FloatingActionButton>(
        find.byType(FloatingActionButton),
      );

      expect(buttonAfterUpload.onPressed, isNotNull);
    },
  );



}
