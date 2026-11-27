// Prüft, wann die Oberfläche weitere Startaktionen für eine Aufnahme sperrt
// oder freigibt.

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
Map<String, dynamic> _row(String id, String status, {String? completed}) => {
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'last_completed_analysis_attempt_id': completed,
};
// Findet den beschrifteten Aktionsknopf in der Zeile der angegebenen Aufnahme.
Finder _button(String id, String label) => find.descendant(
  of: find.ancestor(of: find.text('$id.wav'), matching: find.byType(ListTile)),
  matching: find.widgetWithText(OutlinedButton, label),
);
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
  await _settle(tester);
}

// Baut die Aufnahmeansicht mit der simulierten API für den angegebenen Prüfabschnitt auf.
Future<void> _withScreen(
  WidgetTester tester,
  http.Client client,
  Future<void> Function() check, {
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
    await _settle(tester);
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

// Zwei Klicks können eintreffen, bevor Flutter den Knopf neu gezeichnet hat.
// Auch dann darf die Aktion nur einen Startauftrag absenden.
void main() {
  for (final status in ['uploaded', 'failed']) {
    final label = status == 'uploaded'
        ? 'Analyse starten'
        : 'Analyse wiederholen';
    testWidgets('verhindert bei $status zwei Taps ohne Zwischenpump synchron', (
      tester,
    ) async {
      final response = Completer<http.Response>();
      var posts = 0;
      http.Request? captured;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return _json([_row('a', status)]);
        }
        if (request.method == 'POST') {
          posts++;
          captured = request;
          return response.future;
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        final start = _button('a', label);
        // Kein Pump dazwischen: die alte Widget-Callback bleibt anklickbar.
        await tester.tap(start);
        await tester.tap(start);
        await _flush(tester);
        expect(posts, 1);
        expect(jsonDecode(captured!.body), {'reanalyze': status == 'failed'});
        final busy = _button('a', 'Wird angefordert...');
        expect(busy, findsOneWidget);
        expect(tester.widget<OutlinedButton>(busy).onPressed, isNull);
      }, pending: [response]);
    });
  }

  testWidgets(
    'sperrt nur die angeforderte Aufnahme und lässt Ergebnisse weiter öffnen',
    (tester) async {
      final aResponse = Completer<http.Response>();
      final bResponse = Completer<http.Response>();
      var aPosts = 0;
      var bPosts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return _json([_row('a', 'uploaded'), _row('b', 'failed')]);
        }
        if (request.method == 'POST' &&
            request.url.path == '/recordings/a/analyze') {
          aPosts++;
          return aResponse.future;
        }
        if (request.method == 'POST' &&
            request.url.path == '/recordings/b/analyze') {
          bPosts++;
          return bResponse.future;
        }
        if (request.method == 'GET' &&
            request.url.path.endsWith('/detections')) {
          return _json({'results_state': 'current', 'detections': []});
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(_button('a', 'Analyse starten'));
        await _flush(tester);
        expect(
          tester
              .widget<OutlinedButton>(_button('a', 'Wird angefordert...'))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(_button('b', 'Analyse wiederholen'))
              .onPressed,
          isNotNull,
        );
        await tester.tap(_button('b', 'Analyse wiederholen'));
        await _flush(tester);
        expect(aPosts, 1);
        expect(bPosts, 1);
        expect(
          tester
              .widget<OutlinedButton>(_button('b', 'Wird angefordert...'))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(_button('b', 'Ergebnisse anzeigen'))
              .onPressed,
          isNotNull,
        );
        await tester.tap(_button('b', 'Ergebnisse anzeigen'));
        await _settle(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Keine Vogelarten erkannt'), findsOneWidget);
      }, pending: [aResponse, bResponse]);
    },
  );

  for (final outcome in ['409', '503', 'network', 'timeout']) {
    testWidgets(
      'gibt die Startsperre nach $outcome für einen manuellen Versuch frei',
      (tester) async {
        final response = Completer<http.Response>();
        var posts = 0;
        final expectedMessage = outcome == 'network'
            ? 'Verbindung zum Backend fehlgeschlagen'
            : outcome == 'timeout'
            ? 'Zeitüberschreitung beim Analyseauftrag. Er könnte bereits '
                  'angenommen worden sein. Die Aufnahmenliste wird aktualisiert.'
            : 'Analyseauftrag abgelehnt ($outcome)';
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            return _json([_row('a', 'uploaded')]);
          }
          if (request.method == 'POST') {
            posts++;
            if (posts == 1) return response.future;
            return _json({'analysis_attempt_id': 'retry-attempt'}, 202);
          }
          return _json({}, 404);
        });
        await _withScreen(tester, client, () async {
          await tester.tap(_button('a', 'Analyse starten'));
          await _flush(tester);
          expect(
            tester
                .widget<OutlinedButton>(_button('a', 'Wird angefordert...'))
                .onPressed,
            isNull,
          );
          if (outcome == 'timeout') {
            await _advance(tester, 10);
          } else if (outcome == 'network') {
            response.completeError(http.ClientException('offline'));
          } else {
            response.complete(
              _json({'detail': expectedMessage}, int.parse(outcome)),
            );
          }
          await _settle(tester);
          expect(find.text(expectedMessage), findsOneWidget);
          expect(posts, 1);
          final retry = _button('a', 'Analyse starten');
          expect(tester.widget<OutlinedButton>(retry).onPressed, isNotNull);
          await tester.tap(retry);
          await _flush(tester);
          expect(posts, 2);
        }, pending: [response]);
      },
    );
  }

  for (final terminal in ['done', 'failed']) {
    testWidgets(
      'haelt Wiederholung bis zum passenden $terminal auch fuer alte Callbacks gesperrt',
      (tester) async {
        final response = Completer<http.Response>();
        var posts = 0;
        var gets = 0;
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            gets++;
            return _json([
              _row(
                'a',
                gets < 3 ? 'failed' : terminal,
                // Ohne Abschlusskennung ist die Pollantwort nicht eindeutig.
                completed: gets == 1
                    ? 'old-attempt'
                    : gets == 2
                    ? null
                    : 'new-attempt',
              ),
            ]);
          }
          if (request.method == 'POST') {
            posts++;
            return response.future;
          }
          return _json({}, 404);
        });
        await _withScreen(tester, client, () async {
          final savedCallback = tester
              .widget<OutlinedButton>(_button('a', 'Analyse wiederholen'))
              .onPressed!;
          savedCallback();
          await _flush(tester);
          response.complete(_json({'analysis_attempt_id': 'new-attempt'}, 202));
          await _settle(tester);
          expect(posts, 1);
          expect(
            tester
                .widget<OutlinedButton>(_button('a', 'Analyse wiederholen'))
                .onPressed,
            isNull,
          );
          // Ein gespeicherter Callback darf die deaktivierte UI nicht umgehen.
          savedCallback();
          await _flush(tester);
          expect(posts, 1);
          await _advance(tester, 2);
          expect(gets, 2);
          expect(
            tester
                .widget<OutlinedButton>(_button('a', 'Analyse wiederholen'))
                .onPressed,
            isNull,
          );
          await _advance(tester, 2);
          expect(gets, 3);
          if (terminal == 'failed') {
            expect(
              tester
                  .widget<OutlinedButton>(_button('a', 'Analyse wiederholen'))
                  .onPressed,
              isNotNull,
            );
          } else {
            expect(_button('a', 'Analyse wiederholen'), findsNothing);
            savedCallback();
            await _flush(tester);
            expect(posts, 1);
          }
          await _advance(tester, 6);
          expect(gets, 3);
          expect(posts, 1);
        }, pending: [response]);
      },
    );
  }

  testWidgets(
    'setzt nach Dispose bei verspäteter Startantwort keinen State und keinen Timer',
    (tester) async {
      final response = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([_row('a', 'uploaded')]);
        }
        if (request.method == 'POST') {
          posts++;
          return response.future;
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await tester.tap(_button('a', 'Analyse starten'));
        await _flush(tester);
        expect(posts, 1);
        await tester.pumpWidget(const SizedBox());
        response.complete(_json({'analysis_attempt_id': 'late-attempt'}, 202));
        await _settle(tester);
        await _advance(tester, 6);
        expect(tester.takeException(), isNull);
        expect(gets, 1);
        expect(posts, 1);
      }, pending: [response]);
    },
  );
}
