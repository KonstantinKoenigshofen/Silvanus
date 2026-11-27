// Prüft, wie die Datenansicht gespeicherte Analyseversuche erkennt und bis zum
// Abschluss verfolgt.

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
Map<String, dynamic> _row(
  String status, {
  String? current,
  String? completed,
}) => {
  'id': 'recording',
  'filename': 'forest.wav',
  'status': status,
  'current_analysis_attempt_id': current,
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
    await tester.pumpAndSettle();
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    client.close();
  }
}

// Der Server kann zwischen zwei Listenabrufen mehrere Statuswechsel durchlaufen.
// Die Tests lassen Zwischenstände aus, wie es beim echten Polling vorkommen kann.
void main() {
  for (final terminal in ['done', 'failed']) {
    testWidgets(
      'gibt nach uebersprungenem Folgeversuch $terminal die Bedienung frei',
      (tester) async {
        var gets = 0;
        var posts = 0;
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            gets++;
            return _json([
              gets == 1
                  ? _row('processing', current: 'erster')
                  : _row(terminal, completed: 'folge'),
            ]);
          }
          if (request.method == 'POST') {
            posts++;
            expect(request.url.path, '/recordings/recording/analyze');
            expect(jsonDecode(request.body), {'reanalyze': true});
            return _json({'analysis_attempt_id': 'naechster'}, 202);
          }
          return _json({}, 404);
        });
        await _withScreen(tester, client, () async {
          await _tick(tester);
          expect(
            find.text(terminal == 'done' ? 'Abgeschlossen' : 'Fehlgeschlagen'),
            findsOneWidget,
          );
          final retry = find.widgetWithText(
            OutlinedButton,
            'Analyse wiederholen',
          );
          expect(retry, terminal == 'failed' ? findsOneWidget : findsNothing);
          await _tick(tester, 6);
          expect(gets, 2);
          expect(posts, 0);
          if (terminal == 'failed') {
            expect(tester.widget<OutlinedButton>(retry).onPressed, isNotNull);
            await tester.tap(retry);
            await _flush(tester);
            expect(posts, 1);
            expect(tester.widget<OutlinedButton>(retry).onPressed, isNull);
          }
        });
      },
    );
  }

  testWidgets(
    'beobachtet nach Neustart den gespeicherten queued-Versuch bis zu dessen Abschluss',
    (tester) async {
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([
            gets == 1
                ? _row(
                    'queued',
                    current: 'new-attempt',
                    completed: 'old-attempt',
                  )
                : gets == 2
                ? _row(
                    'processing',
                    current: 'new-attempt',
                    completed: 'old-attempt',
                  )
                : _row('done', completed: 'new-attempt'),
          ]);
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        expect(find.text('Eingereiht'), findsOneWidget);
        expect(find.text('Analyse starten'), findsNothing);
        await _tick(tester);
        expect(gets, 2);
        // Der alte Abschluss bei noch laufendem Auftrag gibt die Sperre nicht frei.
        await _tick(tester);
        expect(
          gets,
          3,
          reason: 'Der beim Neustart gelesene Versuch muss erhalten bleiben.',
        );
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        await _tick(tester, 6);
        expect(gets, 3);
        expect(posts, 0);
      });
    },
  );

  testWidgets(
    'beobachtet queued ohne aktuelle Versuchskennung bis zum Endstatus',
    (tester) async {
      var gets = 0;
      var posts = 0;
      final legacyQueued = _row('queued')
        ..remove('current_analysis_attempt_id');
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([
            gets == 1 ? legacyQueued : _row('done', completed: 'finished'),
          ]);
        }
        if (request.method == 'POST') posts++;
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _tick(tester);
        expect(gets, 2);
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        await _tick(tester, 6);
        expect(gets, 2);
        expect(posts, 0);
      });
    },
  );

  testWidgets('beobachtet lokalen Uploadversuch ueber queued und processing', (
    tester,
  ) async {
    var gets = 0;
    var uploads = 0;
    var analysisPosts = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.path == '/recordings') {
        uploads++;
        return _json({
          'id': 'recording',
          'status': 'uploaded',
          'analysis_status': 'queued',
          'analysis_attempt_id': 'upload-attempt',
        }, 201);
      }
      if (request.method == 'POST') analysisPosts++;
      if (request.method == 'GET' && request.url.path == '/recordings') {
        gets++;
        if (gets == 1) return _json([]);
        return _json([
          gets == 2
              ? _row(
                  'queued',
                  current: 'upload-attempt',
                  completed: 'older-attempt',
                )
              : gets == 3
              ? _row(
                  'processing',
                  current: 'upload-attempt',
                  completed: 'older-attempt',
                )
              : _row('done', completed: 'upload-attempt'),
        ]);
      }
      return _json({}, 404);
    });
    await _withScreen(tester, client, () async {
      await tester.tap(find.text('Aufnahme hochladen'));
      await _flush(tester);
      expect(gets, 2);
      await _tick(tester);
      expect(gets, 3);
      await _tick(tester);
      expect(
        gets,
        4,
        reason: 'Ein laufender Uploadauftrag muss weiter beobachtet werden.',
      );
      await _tick(tester, 6);
      expect(gets, 4);
      expect(uploads, 1);
      expect(analysisPosts, 0);
      expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
    }, upload: true);
  });
}
