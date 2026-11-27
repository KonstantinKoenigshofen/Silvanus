// Prüft Uploadaktionen während einer offenen Dateiauswahl und nach dem
// Schließen der Ansicht.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';

typedef _Selection = ({String filename, List<int> bytes});

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object? value, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  status,
  headers: {'content-type': 'application/json'},
);

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  for (var frame = 0; frame < 5; frame++) {
    await tester.pump();
  }
}

// Lässt ausstehende Animationen und Bildschirmaktualisierungen bis zum Stillstand laufen.
Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle(
    const Duration(milliseconds: 10),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 1),
  );
}

// Liest den Uploadknopf aus dem Widget-Baum, um seinen aktuellen Callback zu prüfen.
FloatingActionButton _uploadButton(WidgetTester tester) =>
    tester.widget<FloatingActionButton>(find.byType(FloatingActionButton));

// Die Dateiauswahl kommt asynchron zurück. Die Tests schließen die Ansicht oder
// lösen während des Wartens die Aktion erneut aus, bevor sie die Auswahl freigeben.
void main() {
  testWidgets(
    'eine nach dem Schließen bestätigte Dateiauswahl startet keinen Upload',
    (tester) async {
      final selection = Completer<_Selection?>();
      var picks = 0;
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([]);
        }
        if (request.method == 'POST' && request.url.path == '/recordings') {
          posts++;
          return _json({'id': 'forest', 'status': 'uploaded'}, 201);
        }
        return _json({}, 404);
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: RecordingsScreen(
              api: RecordingsApi(client: client),
              pickAudioFile: () {
                picks++;
                return selection.future;
              },
            ),
          ),
        );
        await _settle(tester);
        expect(gets, 1);

        _uploadButton(tester).onPressed!();
        await _flush(tester);
        expect(picks, 1);
        expect(posts, 0);
        expect(_uploadButton(tester).onPressed, isNull);

        await tester.pumpWidget(const SizedBox());
        selection.complete((filename: 'forest.wav', bytes: [1, 2, 3]));
        await _flush(tester);
        await tester.pump(const Duration(seconds: 6));
        await _flush(tester);

        expect(
          posts,
          0,
          reason: 'Nach Dispose darf eine späte Auswahl keinen POST auslösen.',
        );
        expect(gets, 1);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        if (!selection.isCompleted) selection.complete(null);
        await _flush(tester);
        client.close();
      }
    },
  );

  testWidgets(
    'gespeicherte Uploadcallbacks bleiben während Auswahl und POST gesperrt',
    (tester) async {
      final selection = Completer<_Selection?>();
      final response = Completer<http.Response>();
      var picks = 0;
      var gets = 0;
      var posts = 0;
      var uploaded = false;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json(
            uploaded
                ? [
                    {
                      'id': 'forest',
                      'filename': 'forest.wav',
                      'status': 'uploaded',
                    },
                  ]
                : [],
          );
        }
        if (request.method == 'POST' && request.url.path == '/recordings') {
          posts++;
          final result = await response.future;
          uploaded = true;
          return result;
        }
        return _json({}, 404);
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: RecordingsScreen(
              api: RecordingsApi(client: client),
              pickAudioFile: () {
                picks++;
                return selection.future;
              },
            ),
          ),
        );
        await _settle(tester);
        expect(gets, 1);

        final savedCallback = _uploadButton(tester).onPressed!;
        savedCallback();
        savedCallback();
        savedCallback();
        expect(picks, 1);
        await _flush(tester);
        expect(posts, 0);
        expect(_uploadButton(tester).onPressed, isNull);
        expect(find.text('Wird hochgeladen...'), findsOneWidget);

        selection.complete((filename: 'forest.wav', bytes: [1, 2, 3]));
        await _flush(tester);
        expect(posts, 1);
        expect(_uploadButton(tester).onPressed, isNull);
        savedCallback();
        await _flush(tester);
        expect(picks, 1);
        expect(posts, 1);
        expect(gets, 1);

        response.complete(_json({'id': 'forest', 'status': 'uploaded'}, 201));
        await _settle(tester);

        expect(picks, 1);
        expect(posts, 1);
        expect(gets, 2);
        expect(find.text('forest.wav'), findsOneWidget);
        expect(_uploadButton(tester).onPressed, isNotNull);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        if (!selection.isCompleted) selection.complete(null);
        if (!response.isCompleted) {
          response.complete(_json({'id': 'forest', 'status': 'uploaded'}, 201));
        }
        await _flush(tester);
        client.close();
      }
    },
  );
}
