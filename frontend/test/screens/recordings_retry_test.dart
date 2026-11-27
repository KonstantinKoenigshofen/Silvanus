// Prüft die manuelle Wiederholung fehlgeschlagener Listenabrufe und ihre
// Rückmeldungen.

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
http.Response _json(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
// Erzeugt eine Beispielzeile für die Aufnahmenliste, deren Status der Test vorgibt.
Map<String, dynamic> _row(String id, String status) => {
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'current_analysis_attempt_id': status == 'queued' || status == 'processing'
      ? 'attempt-$id'
      : null,
  'last_completed_analysis_attempt_id': status == 'done' ? 'attempt-$id' : null,
};
// Findet die Schaltfläche zum erneuten Laden nach einem Fehler.
Finder get _retry => find.widgetWithText(OutlinedButton, 'Erneut versuchen');
// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

// Lässt ausstehende Animationen und Bildschirmaktualisierungen bis zum Stillstand laufen.
Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle(
    const Duration(milliseconds: 10),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 1),
  );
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
        ),
      ),
    );
    if (settle) {
      await _settle(tester);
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

// Nach einem Ladefehler löst die Bedienung von „Erneut versuchen“ einen weiteren
// Abruf aus. Die Tests prüfen die sichtbaren Zustände davor, währenddessen und danach.
void main() {
  for (final failure in ['HTTP 500', 'Netzwerkfehler']) {
    testWidgets(
      'lädt nach $failure erst auf manuellen Wunsch erneut erfolgreich',
      (tester) async {
        var gets = 0;
        var posts = 0;
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            gets++;
            if (gets == 1) {
              if (failure == 'Netzwerkfehler') {
                throw http.ClientException('offline');
              }
              return _json({'detail': 'Serverfehler'}, 500);
            }
            return _json([_row('a', 'uploaded')]);
          }
          if (request.method == 'POST') posts++;
          return _json({}, 404);
        });
        await _withScreen(tester, client, () async {
          expect(
            find.text('Aufnahmen konnten nicht geladen werden.'),
            findsOneWidget,
          );
          expect(_retry, findsOneWidget);
          await _advance(tester, 6);
          expect(
            gets,
            1,
            reason: 'Ein Listenfehler löst keinen automatischen Retry aus.',
          );
          await tester.tap(_retry);
          await _settle(tester);
          expect(gets, 2);
          expect(find.text('a.wav'), findsOneWidget);
          expect(_retry, findsNothing);
          expect(
            find.text('Aufnahmen konnten nicht geladen werden.'),
            findsNothing,
          );
          await _advance(tester, 6);
          expect(gets, 2);
          expect(posts, 0);
        });
      },
    );
  }

  testWidgets(
    'verhindert Doppeltaps und gespeicherte Callbacks während eines offenen Retry',
    (tester) async {
      final response = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 1) return _json({}, 500);
          return response.future;
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        final savedCallback = tester.widget<OutlinedButton>(_retry).onPressed!;
        await tester.tap(_retry);
        await tester.tap(_retry);
        await _flush(tester);
        expect(
          gets,
          2,
          reason: 'Zwei Taps vor dem Neuaufbau dürfen nur einen GET starten.',
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(_retry, findsNothing);
        savedCallback();
        await _flush(tester);
        expect(gets, 2);
        response.complete(_json([_row('a', 'uploaded')]));
        await _settle(tester);
        expect(find.text('a.wav'), findsOneWidget);
        expect(_retry, findsNothing);
        expect(posts, 0);
      }, pending: [response]);
    },
  );

  testWidgets(
    'bietet nach erneutem HTTP-Fehler den Retry an und akzeptiert leeren Erfolg',
    (tester) async {
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return gets < 3 ? _json({}, gets == 1 ? 500 : 503) : _json([]);
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(_retry);
        await _settle(tester);
        expect(gets, 2);
        expect(
          find.text('Aufnahmen konnten nicht geladen werden.'),
          findsOneWidget,
        );
        expect(tester.widget<OutlinedButton>(_retry).onPressed, isNotNull);
        await tester.tap(_retry);
        await _settle(tester);
        expect(gets, 3);
        expect(find.text('Noch keine Aufnahmen vorhanden.'), findsOneWidget);
        expect(_retry, findsNothing);
        await _advance(tester, 6);
        expect(gets, 3);
        expect(posts, 0);
      });
    },
  );

  testWidgets(
    'zeigt beim Retrytimeout die genaue Meldung und gibt den nächsten Versuch frei',
    (tester) async {
      final response = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 1) return _json({}, 500);
          if (gets == 2) return response.future;
          return _json([_row('a', 'uploaded')]);
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(_retry);
        await _flush(tester);
        await _advance(tester, 10);
        await _settle(tester);
        expect(
          find.text(
            'Zeitüberschreitung beim Laden der Aufnahmen. '
            'Bitte prüfe die Verbindung zum Backend.',
          ),
          findsOneWidget,
        );
        expect(gets, 2);
        expect(tester.widget<OutlinedButton>(_retry).onPressed, isNotNull);
        await tester.tap(_retry);
        await _settle(tester);
        expect(gets, 3);
        expect(find.text('a.wav'), findsOneWidget);
        expect(_retry, findsNothing);
        expect(posts, 0);
      }, pending: [response]);
    },
  );

  testWidgets(
    'übernimmt beim Retry entdeckte queued- und processing-Aufträge ins bestehende Polling',
    (tester) async {
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 1) return _json({}, 500);
          return _json([
            _row('a', gets == 2 ? 'queued' : 'done'),
            _row('b', gets == 2 ? 'processing' : 'done'),
          ]);
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(_retry);
        await _settle(tester);
        expect(gets, 2);
        expect(find.text('Eingereiht'), findsOneWidget);
        expect(find.text('In Analyse'), findsOneWidget);
        expect(_retry, findsNothing);
        await _advance(tester, 2);
        await _settle(tester);
        expect(gets, 3);
        expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
        await _advance(tester, 6);
        expect(gets, 3);
        expect(posts, 0);
      });
    },
  );

  testWidgets(
    'startet nach Dispose bei verspätetem Retryerfolg weder Stateänderung noch Polling',
    (tester) async {
      final response = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 1) return _json({}, 500);
          return response.future;
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(_retry);
        await _flush(tester);
        expect(gets, 2);
        await tester.pumpWidget(const SizedBox());
        response.complete(
          _json([_row('a', 'queued'), _row('b', 'processing')]),
        );
        await _settle(tester);
        await _advance(tester, 6);
        expect(tester.takeException(), isNull);
        expect(gets, 2);
        expect(posts, 0);
      }, pending: [response]);
    },
  );

  testWidgets(
    'zeigt während ursprünglichen Ladens und nach leerem Erfolg keinen Retrybutton',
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
          expect(_retry, findsNothing);
          await _advance(tester, 6);
          expect(gets, 1);
          response.complete(_json([]));
          await _settle(tester);
          expect(find.text('Noch keine Aufnahmen vorhanden.'), findsOneWidget);
          expect(_retry, findsNothing);
          await _advance(tester, 6);
          expect(gets, 1);
          expect(posts, 0);
        },
        settle: false,
        pending: [response],
      );
    },
  );
}
