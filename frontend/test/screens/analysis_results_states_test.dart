// Prüft die Darstellung fehlender, aktueller und früherer Ergebnisse im Dialog.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

const _noSuccessfulResults =
    'Noch keine erfolgreichen Analyseergebnisse vorhanden';
const _previousResults = 'Ergebnisse einer früheren Analyse';
const _species = 'Turdus merula_Eurasian Blackbird';
const _detections = <Map<String, dynamic>>[
  {
    'species_name': _species,
    'start_seconds': 0.0,
    'end_seconds': 3.0,
    'confidence': 0.830486,
  },
];

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object value, [int statusCode = 200]) => http.Response(
  jsonEncode(value),
  statusCode,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Lässt ausstehende Animationen und Bildschirmaktualisierungen bis zum Stillstand laufen.
Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle(
  const Duration(milliseconds: 10),
  EnginePhase.sendSemanticsUpdate,
  const Duration(seconds: 1),
);

// Öffnet die Ergebnisse aus der Aufnahmenliste und führt die Anzeigeprüfung aus.
Future<void> _openResults(
  WidgetTester tester, {
  required http.Response response,
  required Future<void> Function() check,
  String listStatus = 'done',
}) async {
  var listGets = 0;
  var detectionGets = 0;
  var posts = 0;
  final client = MockClient((request) async {
    if (request.method == 'GET' && request.url.path == '/recordings') {
      listGets++;
      return _json([
        {
          'id': 'recording',
          'filename': 'forest.wav',
          'status': listStatus,
          'uploaded_at': '2026-10-18T12:00:00Z',
        },
      ]);
    }
    if (request.method == 'GET' &&
        request.url.path == '/recordings/recording/detections') {
      detectionGets++;
      return response;
    }
    if (request.method == 'POST') posts++;
    return http.Response('{}', 404);
  });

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
    expect(find.text('forest.wav'), findsOneWidget);
    await tester.tap(find.text('Ergebnisse anzeigen'));
    await _settle(tester);
    expect(listGets, 1);
    expect(detectionGets, 1);
    await check();
    expect(posts, 0, reason: 'Ergebnisse ansehen startet keine Analyse.');
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    client.close();
  }
}

Future<void> _withResults(
  WidgetTester tester, {
  required String resultsState,
  required String snapshotStatus,
  required List<Map<String, dynamic>> detections,
  required Future<void> Function() check,
  String listStatus = 'done',
  Map<String, dynamic>? provenance,
}) => _openResults(
  tester,
  listStatus: listStatus,
  response: _json({
    'recording_id': 'recording',
    'status': snapshotStatus,
    'results_state': resultsState,
    'analysis_provenance': ?provenance,
    'last_successful_analysis_at': resultsState == 'none'
        ? null
        : '2026-10-20T17:16:59+00:00',
    'detections': detections,
  }),
  check: () async {
    expect(find.byType(AlertDialog), findsOneWidget);
    await check();
  },
);

// Eine leere Trefferliste reicht für die Überschrift im Dialog nicht aus.
// Erfolg, frühere Ergebnisse und fehlende Analyse werden deshalb getrennt durchgespielt.
void main() {
  testWidgets('fehlender Artname meldet die betroffene Aufnahme', (
    tester,
  ) async {
    await _openResults(
      tester,
      response: _json({
        'detail': {
          'code': 'invalid_stored_detection',
          'recording_id': 'recording',
          'message': 'Unabhängiger Backend-Text',
        },
      }, 409),
      check: () async {
        expect(find.byType(AlertDialog), findsNothing);
        final message = find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(
            'Die Analyseergebnisse für „forest.wav“ können nicht angezeigt werden. '
            'Bei mindestens einem gespeicherten Treffer fehlt der Artname.',
          ),
        );
        expect(message, findsOneWidget);
      },
    );
  });

  for (final known in [true, false]) {
    testWidgets('zeigt Analyseherkunft auch ohne Treffer (erfasst: $known)', (
      tester,
    ) async {
      await _withResults(
        tester,
        resultsState: 'current',
        snapshotStatus: 'done',
        detections: [],
        provenance: known
            ? {
                'model_id': 'birdnet/acoustic',
                'model_version': '2.4',
                'settings': {'default_confidence_threshold': 0.1},
              }
            : null,
        check: () async {
          expect(
            find.textContaining(
              known
                  ? 'birdnet/acoustic · 2.4'
                  : 'Analyseherkunft nicht erfasst',
            ),
            findsOneWidget,
          );
          if (known) {
            expect(
              find.textContaining('Konfidenzschwelle 10 %'),
              findsOneWidget,
            );
          }
        },
      );
    });
  }
  testWidgets(
    'fehlgeschlagene Erstanalyse bedeutet keine erfolgreichen Ergebnisse',
    (tester) async {
      await _withResults(
        tester,
        resultsState: 'none',
        snapshotStatus: 'failed',
        listStatus: 'failed',
        detections: const [],
        check: () async {
          expect(find.text(_noSuccessfulResults), findsOneWidget);
          expect(find.text('Keine Vogelarten erkannt'), findsNothing);
          expect(find.text('Aktuelle Ergebnisse'), findsNothing);
          expect(find.text(_previousResults), findsNothing);
        },
      );
    },
  );

  testWidgets('aktuelle erfolgreiche Analyse ohne Treffer bleibt ein Erfolg', (
    tester,
  ) async {
    await _withResults(
      tester,
      resultsState: 'current',
      snapshotStatus: 'done',
      detections: const [],
      check: () async {
        expect(find.text('Analyseergebnisse'), findsOneWidget);
        expect(find.text('Aktuelle Ergebnisse'), findsOneWidget);
        expect(
          find.text('Die Analyse wurde erfolgreich abgeschlossen.'),
          findsOneWidget,
        );
        expect(find.text('Keine Vogelarten erkannt'), findsOneWidget);
        expect(find.text(_noSuccessfulResults), findsNothing);
        expect(find.text(_previousResults), findsNothing);
      },
    );
  });

  testWidgets('aktuelle Erkennungen behalten Art, Zeit und Prozentformat', (
    tester,
  ) async {
    await _withResults(
      tester,
      resultsState: 'current',
      snapshotStatus: 'done',
      detections: _detections,
      check: () async {
        expect(find.text('Aktuelle Ergebnisse'), findsOneWidget);
        expect(find.text(_species), findsOneWidget);
        expect(find.text('83,05 %'), findsOneWidget);
        expect(find.text('0,00–3,00 s'), findsOneWidget);
        expect(find.text('Keine Vogelarten erkannt'), findsNothing);
        expect(find.text(_noSuccessfulResults), findsNothing);
        expect(find.text(_previousResults), findsNothing);
      },
    );
  });

  testWidgets(
    'fehlgeschlagene Reanalyse erhält frühere erfolgreiche Erkennungen',
    (tester) async {
      await _withResults(
        tester,
        resultsState: 'previous',
        snapshotStatus: 'failed',
        listStatus: 'failed',
        detections: _detections,
        check: () async {
          expect(find.text(_previousResults), findsOneWidget);
          expect(
            find.textContaining('Die letzte Analyse war nicht erfolgreich.'),
            findsOneWidget,
          );
          expect(find.text(_species), findsOneWidget);
          expect(find.text('83,05 %'), findsOneWidget);
          expect(find.text(_noSuccessfulResults), findsNothing);
          expect(find.text('Aktuelle Ergebnisse'), findsNothing);
        },
      );
    },
  );

  testWidgets(
    'eingereihte Reanalyse wird anhand des Ergebnissnapshots beschrieben',
    (tester) async {
      // Die Aufnahmenliste wurde früher abgerufen und zeigt noch done.
      // Für den Dialog zählt der neuere Zustand der Ergebnisantwort.
      await _withResults(
        tester,
        resultsState: 'previous',
        snapshotStatus: 'queued',
        detections: _detections,
        check: () async {
          expect(find.text(_previousResults), findsOneWidget);
          expect(find.text('Die neue Analyse ist eingereiht.'), findsOneWidget);
          expect(
            find.textContaining('Die letzte Analyse war nicht erfolgreich.'),
            findsNothing,
          );
          expect(find.text(_species), findsOneWidget);
          expect(find.text('Aktuelle Ergebnisse'), findsNothing);
        },
      );
    },
  );

  testWidgets('laufende Reanalyse wird nicht als fehlgeschlagen bezeichnet', (
    tester,
  ) async {
    await _withResults(
      tester,
      resultsState: 'previous',
      snapshotStatus: 'processing',
      detections: _detections,
      check: () async {
        expect(find.text(_previousResults), findsOneWidget);
        expect(find.text('Die neue Analyse läuft noch.'), findsOneWidget);
        expect(
          find.textContaining('Die letzte Analyse war nicht erfolgreich.'),
          findsNothing,
        );
        expect(find.text(_species), findsOneWidget);
        expect(find.text(_noSuccessfulResults), findsNothing);
      },
    );
  });

  testWidgets(
    'früherer Erfolg ohne Treffer ist nicht fehlende Analysehistorie',
    (tester) async {
      await _withResults(
        tester,
        resultsState: 'previous',
        snapshotStatus: 'failed',
        listStatus: 'failed',
        detections: const [],
        check: () async {
          expect(find.text(_previousResults), findsOneWidget);
          expect(
            find.text(
              'In der früheren Analyse wurden keine Vogelarten erkannt.',
            ),
            findsOneWidget,
          );
          expect(find.text(_noSuccessfulResults), findsNothing);
          expect(find.text('Keine Vogelarten erkannt'), findsNothing);
        },
      );
    },
  );

  testWidgets(
    'Schließen führt aus dem Ergebnisdialog zurück zur Aufnahmenliste',
    (tester) async {
      await _withResults(
        tester,
        resultsState: 'current',
        snapshotStatus: 'done',
        detections: _detections,
        check: () async {
          expect(find.text(_species), findsOneWidget);
          await tester.tap(find.text('Schließen'));
          await _settle(tester);
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.text('forest.wav'), findsOneWidget);
          expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
          expect(find.text(_species), findsNothing);
        },
      );
    },
  );
}
