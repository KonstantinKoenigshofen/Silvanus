// Prüft, wann die Datenansicht Statusabfragen für laufende Analysen aufnimmt
// und beendet.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
// Erzeugt eine Beispielzeile für die Aufnahmenliste, deren Status der Test vorgibt.
Map<String, dynamic> _row(String id, String status, [String? completed]) => {
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'last_completed_analysis_attempt_id': completed,
};
// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

// Rückt die Testuhr bis zur nächsten Statusabfrage vor und verarbeitet deren Aktualisierungen.
Future<void> _tick(WidgetTester tester, [int seconds = 2]) async {
  await tester.pump(Duration(seconds: seconds));
  await _flush(tester);
}

// Baut die Aufnahmeansicht mit der simulierten API für den angegebenen Prüfabschnitt auf.
Future<void> _withScreen(
  WidgetTester tester,
  http.Client client,
  Future<void> Function() check, {
  bool upload = false,
  bool settle = true,
}) async {
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          api: RecordingsApi(client: client),
          analysisApi: AnalysisApi(
            client: client,
            baseUrl: Uri.parse('http://127.0.0.1:8000'),
          ),
          pickAudioFile: upload
              ? () async => (
                  filename: 'fresh.wav',
                  bytes: utf8.encode('TEST_AUDIO_CONTENT'),
                )
              : null,
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    client.close();
  }
}

// Schon beim ersten Öffnen kann der Server eine laufende Analyse melden.
// Die Ansicht soll dann weiter nach dem Status fragen, bis der Auftrag abgeschlossen ist.
void main() {
  for (final terminal in ['done', 'failed']) {
    testWidgets(
      'nimmt processing bis $terminal ohne neuen Analyseauftrag wieder auf',
      (tester) async {
        var gets = 0;
        var posts = 0;
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            gets++;
            return _json([
              _row(
                'ongoing',
                gets == 1 ? 'processing' : terminal,
                gets == 1 ? 'old-completed' : 'new-completed',
              ),
            ]);
          }
          if (request.method == 'POST') posts++;
          return _json({}, 404);
        });
        await _withScreen(tester, client, () async {
          expect(find.text('In Analyse'), findsOneWidget);
          await _tick(tester);
          expect(gets, 2);
          expect(
            find.text(terminal == 'done' ? 'Abgeschlossen' : 'Fehlgeschlagen'),
            findsOneWidget,
          );
          expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
          await _tick(tester, 6);
          expect(gets, 2, reason: 'Nach Abschluss muss das Polling stoppen.');
          expect(posts, 0);
        });
      },
    );
  }

  testWidgets('nimmt den nächsten processing-Auftrag vor dem Timerstopp auf', (
    tester,
  ) async {
    var gets = 0;
    var posts = 0;
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/recordings') {
        gets++;
        return _json([
          _row('a', gets == 1 ? 'processing' : 'done'),
          _row(
            'b',
            gets == 1
                ? 'uploaded'
                : gets == 2
                ? 'processing'
                : 'done',
          ),
        ]);
      }
      if (request.method == 'POST') posts++;
      return _json({}, 404);
    });
    await _withScreen(tester, client, () async {
      await _tick(tester);
      expect(gets, 2);
      expect(find.text('In Analyse'), findsOneWidget);
      await _tick(tester);
      expect(gets, 3);
      expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
      await _tick(tester, 6);
      expect(gets, 3);
      expect(posts, 0);
    });
  });

  testWidgets('pollt ohne processing weder uploaded noch fertige Aufnahmen', (
    tester,
  ) async {
    var gets = 0;
    var posts = 0;
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/recordings') {
        gets++;
        return _json([
          _row('a', 'uploaded'),
          _row('b', 'done'),
          _row('c', 'failed'),
        ]);
      }
      if (request.method == 'POST') posts++;
      return _json({}, 404);
    });
    await _withScreen(tester, client, () async {
      await _tick(tester, 6);
      expect(gets, 1);
      expect(posts, 0);
      expect(find.text('Analyse starten'), findsOneWidget);
    });
  });

  testWidgets(
    'startet nach dispose bei verspäteter Anfangsantwort keinen Timer',
    (tester) async {
      final initialResponse = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return initialResponse.future;
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        expect(gets, 1);
        await tester.pumpWidget(const SizedBox());
        initialResponse.complete(_json([_row('late', 'processing')]));
        await _flush(tester);
        await _tick(tester, 6);
        expect(gets, 1);
        expect(posts, 0);
        expect(tester.takeException(), isNull);
      }, settle: false);
    },
  );

  testWidgets(
    'bewahrt die Upload-Versuchskennung beim Entdecken von processing',
    (tester) async {
      var gets = 0;
      var uploads = 0;
      var analysisPosts = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/recordings') {
          uploads++;
          return _json({
            'id': 'fresh',
            'status': 'uploaded',
            'analysis_status': 'queued',
            'analysis_attempt_id': 'new-attempt',
          }, 201);
        }
        if (request.method == 'POST') analysisPosts++;
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 1) return _json([]);
          return _json([
            _row(
              'fresh',
              gets < 4 ? 'processing' : 'done',
              gets < 4 ? 'old-completed' : 'new-attempt',
            ),
          ]);
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(find.text('Aufnahme hochladen'));
        await _flush(tester);
        expect(gets, 2);
        expect(find.text('In Analyse'), findsOneWidget);
        await _tick(tester);
        expect(gets, 3);
        // Ein alter Abschluss bei processing beendet den laufenden Auftrag nicht.
        await _tick(tester);
        expect(
          gets,
          4,
          reason: 'Die erwartete Versuchskennung muss erhalten bleiben.',
        );
        await _tick(tester, 6);
        expect(gets, 4);
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        expect(uploads, 1);
        expect(analysisPosts, 0);
      }, upload: true);
    },
  );
}
