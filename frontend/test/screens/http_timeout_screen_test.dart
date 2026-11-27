// Prüft Meldungen und erneute Bedienbarkeit nach HTTP-Zeitüberschreitungen in
// der Datenansicht.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

const _listTimeout =
    'Zeitüberschreitung beim Laden der Aufnahmen. '
    'Bitte prüfe die Verbindung zum Backend.';
const _uploadTimeout =
    'Zeitüberschreitung beim Upload. Die Aufnahme könnte '
    'bereits gespeichert sein. Prüfe die Aufnahmenliste, bevor du sie erneut hochlädst.';
const _startTimeout =
    'Zeitüberschreitung beim Analyseauftrag. Er könnte bereits '
    'angenommen worden sein. Die Aufnahmenliste wird aktualisiert.';
const _resultsTimeout =
    'Zeitüberschreitung beim Laden der Analyseergebnisse. '
    'Bitte versuche es erneut.';
const _pollingWarning =
    'Analysestatus konnte wegen einer Zeitüberschreitung '
    'nicht aktualisiert werden. Die angezeigten Daten können veraltet sein. '
    'Neuer Versuch erfolgt automatisch.';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
// Erzeugt eine Beispielantwort des Backends für den Abruf des Aufnahmebestands.
List<Map<String, dynamic>> _recordings(String status) => [
  {
    'id': 'recording',
    'filename': 'forest.wav',
    'status': status,
    'current_analysis_attempt_id': status == 'queued' || status == 'processing'
        ? 'attempt'
        : null,
    'last_completed_analysis_attempt_id': status == 'done' ? 'attempt' : null,
  },
];
// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

// Rückt die simulierte Uhr vor und verarbeitet die dadurch ausgelösten UI-Aktualisierungen.
Future<void> _advance(WidgetTester tester, int seconds) async {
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
  List<Completer<http.Response>> pending = const [],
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
                  filename: 'forest.wav',
                  bytes: utf8.encode('TEST_AUDIO_CONTENT'),
                )
              : null,
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await _flush(tester);
    }
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    for (final response in pending) {
      if (!response.isCompleted) response.complete(_json([]));
    }
    await _flush(tester);
    client.close();
  }
}

// Eine verspätete Serverantwort kann nach der Fehlermeldung noch eintreffen.
// Entscheidend ist, welche Liste und welche Bedienmöglichkeiten die Oberfläche dann zeigt.
void main() {
  testWidgets(
    'beendet bei einer hängenden Anfangsliste den Ladezustand mit verständlicher Meldung',
    (tester) async {
      final response = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return response.future;
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(
        tester,
        client,
        () async {
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          await _advance(tester, 10);
          expect(find.text(_listTimeout), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(gets, 1);
          expect(posts, 0);
        },
        settle: false,
        pending: [response],
      );
    },
  );

  testWidgets(
    'gibt nach Uploadtimeout den Button frei und findet einen bereits gespeicherten Auftrag',
    (tester) async {
      final response = Completer<http.Response>();
      var uploads = 0;
      var analysisPosts = 0;
      var gets = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/recordings') {
          uploads++;
          return response.future;
        }
        if (request.method == 'POST') analysisPosts++;
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json(uploads == 0 ? [] : _recordings('queued'));
        }
        return _json({}, 404);
      });
      await _withScreen(
        tester,
        client,
        () async {
          await tester.tap(find.text('Aufnahme hochladen'));
          await _flush(tester);
          expect(find.text('Wird hochgeladen...'), findsOneWidget);
          await _advance(tester, 60);
          expect(find.text(_uploadTimeout), findsOneWidget);
          expect(find.text('forest.wav'), findsOneWidget);
          expect(find.text('Eingereiht'), findsOneWidget);
          expect(
            tester
                .widget<FloatingActionButton>(find.byType(FloatingActionButton))
                .onPressed,
            isNotNull,
          );
          expect(gets, 2);
          expect(uploads, 1);
          expect(analysisPosts, 0);
        },
        upload: true,
        pending: [response],
      );
    },
  );

  testWidgets(
    'lädt nach unbestätigtem Analyseauftrag den Status ohne zweiten POST neu',
    (tester) async {
      final response = Completer<http.Response>();
      var analysisPosts = 0;
      var gets = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST' &&
            request.url.path == '/recordings/recording/analyze') {
          analysisPosts++;
          return response.future;
        }
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json(_recordings(analysisPosts == 0 ? 'uploaded' : 'queued'));
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(find.text('Analyse starten'));
        await _flush(tester);
        await _advance(tester, 10);
        expect(find.text(_startTimeout), findsOneWidget);
        expect(find.text('Eingereiht'), findsOneWidget);
        expect(find.text('Analyse starten'), findsNothing);
        expect(gets, 2);
        expect(analysisPosts, 1);
      }, pending: [response]);
    },
  );

  testWidgets('meldet Ergebnistimeout und öffnet keinen leeren Dialog', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    var resultGets = 0;
    var posts = 0;
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/recordings') {
        return _json(_recordings('done'));
      }
      if (request.method == 'GET' && request.url.path.endsWith('/detections')) {
        resultGets++;
        return response.future;
      }
      if (request.method == 'POST') posts++;
      return _json({}, 404);
    });
    await _withScreen(tester, client, () async {
      await tester.tap(find.text('Ergebnisse anzeigen'));
      await _flush(tester);
      await _advance(tester, 10);
      expect(find.text(_resultsTimeout), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('forest.wav'), findsOneWidget);
      expect(resultGets, 1);
      expect(posts, 0);
    }, pending: [response]);
  });

  testWidgets(
    'setzt Polling nach hängendem GET fort und ignoriert dessen verspätete Antwort',
    (tester) async {
      final stalled = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 2) return stalled.future;
          return _json(_recordings(gets == 1 ? 'queued' : 'done'));
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _advance(tester, 2);
        expect(gets, 2);
        await _advance(tester, 10);
        await _advance(tester, 2);
        expect(gets, 3);
        expect(stalled.isCompleted, isFalse);
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        stalled.complete(_json(_recordings('processing')));
        await _flush(tester);
        expect(find.text('In Analyse'), findsNothing);
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        await _advance(tester, 6);
        expect(gets, 3);
        expect(posts, 0);
      }, pending: [stalled]);
    },
  );

  testWidgets(
    'zeigt beim Pollingtimeout alte Daten mit einem Hinweis bis zum nächsten Erfolg',
    (tester) async {
      final stalled = Completer<http.Response>();
      final recovery = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 1) return _json(_recordings('queued'));
          return gets == 2 ? stalled.future : recovery.future;
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _advance(tester, 2);
        expect(gets, 2);
        await _advance(tester, 10);
        expect(find.text(_pollingWarning), findsOneWidget);
        expect(find.text('forest.wav'), findsOneWidget);
        expect(find.text('Eingereiht'), findsOneWidget);
        await _advance(tester, 2);
        expect(gets, 3);
        expect(find.text(_pollingWarning), findsOneWidget);
        recovery.complete(_json(_recordings('done')));
        // Antwortstream, neue FutureBuilder-Future und Liste fertig aufbauen.
        // Kurz begrenzen, damit ein echter Ladefehler sofort auffällt.
        await tester.pumpAndSettle(
          const Duration(milliseconds: 10),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 1),
        );
        expect(find.text(_pollingWarning), findsNothing);
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        await _advance(tester, 6);
        expect(gets, 3);
        expect(posts, 0);
      }, pending: [stalled, recovery]);
    },
  );
}
