// Prüft, wie sich Aufnahmezeit und Ort im Dialog bearbeiten, löschen und
// validieren lassen.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Ein geleertes Feld steht für eine Löschung. Der Test verfolgt die Bearbeitung
// bis zum Speichern und prüft, wie sich ein ungültiger Zeitpunkt im Dialog korrigieren lässt.
void main() {
  testWidgets(
    'Aufnahmedaten nachtragen, einzeln löschen und Änderungen verwerfen',
    (tester) async {
      final row = <String, dynamic>{
        'id': 'old',
        'filename': 'wald.wav',
        'status': 'done',
        'uploaded_at': '2026-05-28T16:00:00Z',
      };
      final patches = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return http.Response.bytes(
            utf8.encode(jsonEncode([row])),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        expect(request.method, 'PATCH');
        expect(request.url.path, '/recordings/old');
        final patch =
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
        patches.add(patch);
        row.addAll(patch);
        return http.Response('', 204);
      });
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(api: RecordingsApi(client: client)),
        ),
      );
      await tester.pumpAndSettle();
      // Tippt die angegebene Beschriftung an und wartet auf die aktualisierte Ansicht.
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      final time = find.widgetWithText(TextField, 'Aufnahmezeitpunkt');
      final location = find.widgetWithText(TextField, 'Standort oder Gebiet');
      await tap('Aufnahmedaten');
      expect(tester.widget<TextField>(time).controller!.text, isEmpty);
      await tester.enterText(time, '2025-05-12 05:30:15+02:00');
      await tester.enterText(location, ' Südufer ');
      await tap('Speichern');
      expect(patches.single, {
        'recorded_at': '2025-05-12T05:30:15+02:00',
        'location': 'Südufer',
      });
      await tap('Aufnahmedaten');
      expect(
        tester.widget<TextField>(time).controller!.text,
        '2025-05-12 05:30:15+02:00',
      );
      expect(tester.widget<TextField>(location).controller!.text, 'Südufer');
      await tester.enterText(location, '');
      await tap('Speichern');
      expect(patches.last, {'location': null});
      await tap('Aufnahmedaten');
      await tester.enterText(time, '');
      await tap('Abbrechen');
      expect(patches, hasLength(2));
    },
  );

  testWidgets(
    'ungültige Zeitangabe kann im geöffneten Dialog korrigiert werden',
    (tester) async {
      var saved = false;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            '[{"id":"one","filename":"wald.wav","status":"done"}]',
            200,
          );
        }
        if (jsonDecode(request.body)['recorded_at'] ==
            '2025-05-12T05:30+02:00') {
          saved = true;
          return http.Response('', 204);
        }
        return http.Response(
          '{"detail":[{"loc":["body","recorded_at"]}]}',
          422,
        );
      });
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(api: RecordingsApi(client: client)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aufnahmedaten'));
      await tester.pumpAndSettle();
      final time = find.widgetWithText(TextField, 'Aufnahmezeitpunkt');
      await tester.enterText(time, '2025-02-30 06:00');
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(time).controller!.text,
        '2025-02-30 06:00',
      );
      expect(
        find.textContaining('Bitte prüfe Datum, Uhrzeit und UTC-Versatz'),
        findsOneWidget,
      );
      await tester.enterText(time, '2025-05-12 05:30+02:00');
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(saved, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );
}
