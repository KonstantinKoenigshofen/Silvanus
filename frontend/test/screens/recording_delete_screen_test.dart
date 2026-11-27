// Prüft Löschdialog, Sperren und Rückmeldungen beim Entfernen einer Aufnahme in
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

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json'},
);

// Erzeugt eine Beispielzeile für die Aufnahmenliste, deren Status der Test vorgibt.
Map<String, dynamic> _row(
  String id,
  String status, {
  String? currentAttempt,
  String? completedAttempt,
}) => {
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'current_analysis_attempt_id': currentAttempt,
  'last_completed_analysis_attempt_id': completedAttempt,
};

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

// Lässt die simulierte Uhr und die Dialoganimation im Widget-Test weiterlaufen.
Future<void> _animate(WidgetTester tester) async {
  await _flush(tester);
  await tester.pump(const Duration(milliseconds: 250));
  await _flush(tester);
}

// Rückt die simulierte Uhr vor und verarbeitet die dadurch ausgelösten UI-Aktualisierungen.
Future<void> _advance(WidgetTester tester, int seconds) async {
  await tester.pump(Duration(seconds: seconds));
  await _flush(tester);
}

// Findet die beschriftete Aktion für die Prüfung ihrer Anzeige oder Bedienbarkeit.
Finder _action(String id, String label) => find.descendant(
  of: find.ancestor(of: find.text('$id.wav'), matching: find.byType(ListTile)),
  matching: find.widgetWithText(OutlinedButton, label),
);

// Prüft, dass sich für die gewählte Aufnahme keine Löschung auslösen lässt.
void _expectDeleteBlocked(WidgetTester tester, String id) {
  final button = _action(id, 'Löschen');
  // Eine unzulässige Aktion darf ausgeblendet oder deaktiviert sein.
  if (button.evaluate().isEmpty) return;
  expect(button, findsOneWidget);
  expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
}

// Öffnet über die Aufnahmezeile den Bestätigungsdialog für die gewünschte Löschung.
Future<void> _openDelete(WidgetTester tester, String id) async {
  final button = _action(id, 'Löschen');
  expect(button, findsOneWidget);
  expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
  await tester.tap(button);
  await _animate(tester);
  expect(find.text('Aufnahme löschen?'), findsOneWidget);
}

// Bestätigt die Löschung über die Schaltfläche im Dialog.
Future<void> _confirm(WidgetTester tester) async {
  final confirm = find.widgetWithText(FilledButton, 'Endgültig löschen');
  expect(confirm, findsOneWidget);
  await tester.tap(confirm);
  await _animate(tester);
}

// Wechselt über die Navigation in den gewünschten Bereich.
Future<void> _selectTab(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(TextButton, label));
  await _flush(tester);
}

// Legt die Fenstergröße für diesen Durchlauf des Widget-Tests fest.
void _setSize(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

// Baut die Aufnahmeansicht mit der simulierten API für den angegebenen Prüfabschnitt auf.
Future<void> _withScreen(
  WidgetTester tester,
  http.Client client,
  Future<void> Function() check, {
  bool upload = false,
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
                  filename: 'fresh.wav',
                  bytes: utf8.encode('TEST_AUDIO_CONTENT'),
                )
              : null,
        ),
      ),
    );
    await tester.pumpAndSettle(
      const Duration(milliseconds: 10),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 1),
    );
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    // Auch frühe RED-Asserts hinterlassen keine offenen HTTP-Timeout-Timer.
    for (final response in pending) {
      if (!response.isCompleted) response.complete(_json([]));
    }
    await _flush(tester);
    client.close();
  }
}

// Der Löschknopf öffnet zunächst eine Rückfrage. Die Tests unterscheiden die
// Folgen des Abbrechens von denen eines ans Backend gesendeten Löschauftrags.
void main() {
  testWidgets(
    'erklärt die Löschfolge im Dialog und verwirft den Auftrag bei Abbrechen',
    (tester) async {
      var gets = 0;
      var deletes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([_row('target', 'done')]);
        }
        if (request.method == 'DELETE') deletes++;
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        await _openDelete(tester, 'target');
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining('target.wav'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining(RegExp('WAV', caseSensitive: false)),
          ),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining(
              RegExp('Ergebnis', caseSensitive: false),
            ),
          ),
          findsWidgets,
        );
        expect(
          find.widgetWithText(FilledButton, 'Endgültig löschen'),
          findsOneWidget,
        );
        expect(deletes, 0);

        await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
        await _animate(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('target.wav'), findsOneWidget);
        expect(
          tester.widget<OutlinedButton>(_action('target', 'Löschen')).onPressed,
          isNotNull,
        );
        expect(find.text('Aufnahme gelöscht.'), findsNothing);
        expect(deletes, 0);
        expect(gets, 1);
      });
    },
  );

  testWidgets(
    'sperrt vor dem Dialog gegen Doppelcallbacks und erhält die Sperre beim Tabwechsel',
    (tester) async {
      final response = Completer<http.Response>();
      var deletes = 0;
      var gets = 0;
      final startedIds = <String>[];
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([
            if (deletes == 0) _row('target', 'uploaded'),
            _row(
              'other',
              startedIds.isEmpty ? 'uploaded' : 'queued',
              currentAttempt: startedIds.isEmpty ? null : 'other-attempt',
            ),
          ]);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return response.future;
        }
        if (request.method == 'POST' && request.url.path.endsWith('/analyze')) {
          startedIds.add(request.url.path);
          return _json({'analysis_attempt_id': 'other-attempt'}, 202);
        }
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        final delete = _action('target', 'Löschen');
        expect(delete, findsOneWidget);
        final callback = tester.widget<OutlinedButton>(delete).onPressed!;
        final staleStart = tester
            .widget<OutlinedButton>(_action('target', 'Analyse starten'))
            .onPressed!;
        callback();
        callback();
        await _animate(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Aufnahme löschen?'), findsOneWidget);
        expect(deletes, 0);
        // Auch ein vor der Sperre gespeicherter Startcallback darf nicht durchkommen.
        staleStart();
        await _flush(tester);
        expect(startedIds, isEmpty);

        await _confirm(tester);
        expect(deletes, 1);
        expect(find.byType(AlertDialog), findsNothing);
        await _selectTab(tester, 'Chat');
        await _selectTab(tester, 'Datenbestand');
        final deleting = _action('target', 'Wird gelöscht...');
        expect(deleting, findsOneWidget);
        expect(tester.widget<OutlinedButton>(deleting).onPressed, isNull);
        callback();
        await _flush(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(deletes, 1);

        // Eine andere Aufnahme bleibt während des Löschens benutzbar.
        await tester.tap(_action('other', 'Analyse starten'));
        await _flush(tester);
        expect(startedIds, ['/recordings/other/analyze']);
        response.complete(http.Response('', 204));
        await _animate(tester);
        expect(find.text('target.wav'), findsNothing);
        expect(find.text('other.wav'), findsOneWidget);
        expect(deletes, 1);
        expect(gets, greaterThanOrEqualTo(2));
      }, pending: [response]);
    },
  );

  testWidgets(
    'erlaubt Löschen nur ohne laufende oder lokal gestartete Analyse',
    (tester) async {
      _setSize(tester, 1440, 1600);
      final startResponse = Completer<http.Response>();
      var deletes = 0;
      var analysisPosts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return _json([
            _row('uploaded', 'uploaded'),
            _row('done', 'done'),
            _row('failed', 'failed'),
            _row('queued', 'queued', currentAttempt: 'queued-attempt'),
            _row('processing', 'processing', currentAttempt: 'running-attempt'),
            _row('server-current', 'done', currentAttempt: 'new-attempt'),
            _row('unknown', 'future-state'),
          ]);
        }
        if (request.method == 'POST' &&
            request.url.path == '/recordings/uploaded/analyze') {
          analysisPosts++;
          return startResponse.future;
        }
        if (request.method == 'DELETE') deletes++;
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        for (final id in ['uploaded', 'done', 'failed']) {
          final button = _action(id, 'Löschen');
          expect(button, findsOneWidget);
          expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
        }
        for (final id in [
          'queued',
          'processing',
          'server-current',
          'unknown',
        ]) {
          _expectDeleteBlocked(tester, id);
        }
        await tester.tap(_action('uploaded', 'Analyse starten'));
        await _flush(tester);
        expect(analysisPosts, 1);
        expect(_action('uploaded', 'Wird angefordert...'), findsOneWidget);
        _expectDeleteBlocked(tester, 'uploaded');

        startResponse.complete(
          _json({'analysis_attempt_id': 'local-attempt'}, 202),
        );
        await _flush(tester);
        _expectDeleteBlocked(tester, 'uploaded');
        expect(deletes, 0);
      }, pending: [startResponse]);
    },
  );

  testWidgets(
    'prüft nach der Bestätigung erneut auf inzwischen entdeckte Analyseaufträge',
    (tester) async {
      var gets = 0;
      var deletes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([
            _row(
              'target',
              gets == 1 ? 'done' : 'processing',
              currentAttempt: gets == 1 ? null : 'new-attempt',
            ),
            _row('worker', 'processing', currentAttempt: 'worker-attempt'),
          ]);
        }
        if (request.method == 'DELETE') deletes++;
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        await _openDelete(tester, 'target');
        await _advance(tester, 2);
        expect(gets, 2);
        expect(find.text('Aufnahme löschen?'), findsOneWidget);
        await _confirm(tester);
        expect(deletes, 0);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('target.wav'), findsOneWidget);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.textContaining(
              RegExp('Analyse|analysiert|Auftrag', caseSensitive: false),
            ),
          ),
          findsOneWidget,
        );
        expect(find.text('Aufnahme gelöscht.'), findsNothing);
        _expectDeleteBlocked(tester, 'target');
      });
    },
  );

  for (final status in [204, 404]) {
    testWidgets(
      'entfernt die Aufnahme nach HTTP $status trotz veralteter Neuladung dauerhaft',
      (tester) async {
        var gets = 0;
        var deletes = 0;
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            gets++;
            // Ein alter Serverstand darf eine erfolgreich gelöschte Zeile nicht zurückbringen.
            return _json([_row('target', 'done'), _row('other', 'uploaded')]);
          }
          if (request.method == 'DELETE' &&
              request.url.path == '/recordings/target') {
            deletes++;
            return http.Response('', status);
          }
          return _json({}, 404);
        });

        await _withScreen(tester, client, () async {
          await _openDelete(tester, 'target');
          await _confirm(tester);
          expect(deletes, 1);
          expect(gets, 2);
          expect(find.text('target.wav'), findsNothing);
          expect(find.text('other.wav'), findsOneWidget);
          expect(find.text('Aufnahme gelöscht.'), findsOneWidget);
          expect(find.byType(AlertDialog), findsNothing);
          await _advance(tester, 4);
          expect(find.text('target.wav'), findsNothing);
          expect(deletes, 1);
        });
      },
    );
  }

  testWidgets(
    'übernimmt bei HTTP 409 die Backendmeldung und aktualisiert den Analysestatus',
    (tester) async {
      const detail =
          'Die Aufnahme wird gerade analysiert und kann nicht gelöscht werden.';
      var gets = 0;
      var deletes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([
            _row(
              'target',
              gets == 1 ? 'done' : 'queued',
              currentAttempt: gets == 1 ? null : 'new-attempt',
            ),
          ]);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return _json({'detail': detail}, 409);
        }
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        await _openDelete(tester, 'target');
        await _confirm(tester);
        expect(deletes, 1);
        expect(gets, 2);
        expect(find.text(detail), findsOneWidget);
        expect(find.text('target.wav'), findsOneWidget);
        expect(find.text('Eingereiht'), findsOneWidget);
        expect(find.text('Aufnahme gelöscht.'), findsNothing);
        _expectDeleteBlocked(tester, 'target');
      });
    },
  );

  testWidgets(
    'klärt einen Löschtimeout per GET und sendet keinen zweiten DELETE',
    (tester) async {
      final response = Completer<http.Response>();
      var gets = 0;
      var deletes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json(deletes == 0 ? [_row('target', 'done')] : []);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return response.future;
        }
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        await _openDelete(tester, 'target');
        await _confirm(tester);
        expect(deletes, 1);
        await _advance(tester, 10);
        final timeoutText = find.textContaining('Zeitüberschreitung');
        expect(timeoutText, findsOneWidget);
        final message = tester.widget<Text>(timeoutText).data!;
        expect(message.toLowerCase(), contains('lösch'));
        expect(message, matches(RegExp('bereits|unklar|könnte')));
        expect(gets, 2);
        expect(find.text('target.wav'), findsNothing);
        expect(find.text('Aufnahme gelöscht.'), findsNothing);
        await _advance(tester, 20);
        expect(deletes, 1);

        response.complete(http.Response('', 204));
        await _flush(tester);
        expect(deletes, 1);
        expect(find.text('Aufnahme gelöscht.'), findsNothing);
      }, pending: [response]);
    },
  );

  testWidgets(
    'lässt eine vor dem Löschen gestartete Pollantwort die Aufnahme nicht wiederbeleben',
    (tester) async {
      final oldPoll = Completer<http.Response>();
      var gets = 0;
      var deletes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          if (gets == 2) return oldPoll.future;
          return _json([
            if (gets == 1) _row('target', 'done'),
            _row(
              'worker',
              gets == 1 ? 'queued' : 'done',
              currentAttempt: gets == 1 ? 'worker-attempt' : null,
              completedAttempt: gets == 1 ? null : 'worker-attempt',
            ),
          ]);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return http.Response('', 204);
        }
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        await _advance(tester, 2);
        expect(gets, 2);
        await _openDelete(tester, 'target');
        await _confirm(tester);
        expect(gets, 3);
        expect(find.text('target.wav'), findsNothing);
        expect(_action('worker', 'Ergebnisse anzeigen'), findsOneWidget);

        oldPoll.complete(
          _json([
            _row('target', 'done'),
            _row('worker', 'processing', currentAttempt: 'worker-attempt'),
          ]),
        );
        await _flush(tester);
        expect(find.text('target.wav'), findsNothing);
        expect(_action('worker', 'Ergebnisse anzeigen'), findsOneWidget);
        expect(find.text('In Analyse'), findsNothing);
        expect(deletes, 1);
      }, pending: [oldPoll]);
    },
  );

  testWidgets(
    'öffnet für eine während des Ergebnisabrufs gelöschte Aufnahme keinen Ergebnisdialog',
    (tester) async {
      final results = Completer<http.Response>();
      var deletes = 0;
      var resultGets = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return _json(deletes == 0 ? [_row('target', 'done')] : []);
        }
        if (request.method == 'GET' &&
            request.url.path == '/recordings/target/detections') {
          resultGets++;
          return results.future;
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return http.Response('', 204);
        }
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        await tester.tap(_action('target', 'Ergebnisse anzeigen'));
        await _flush(tester);
        expect(resultGets, 1);
        await _openDelete(tester, 'target');
        await _confirm(tester);
        expect(find.text('target.wav'), findsNothing);
        results.complete(
          _json({
            'status': 'done',
            'results_state': 'current',
            'detections': [
              {
                'species_name': 'Turdus merula_Eurasian Blackbird',
                'start_seconds': 0.0,
                'end_seconds': 3.0,
                'confidence': 0.83,
              },
            ],
          }),
        );
        await _animate(tester);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Analyseergebnisse'), findsNothing);
        expect(find.text('Turdus merula_Eurasian Blackbird'), findsNothing);
        expect(deletes, 1);
      }, pending: [results]);
    },
  );

  testWidgets(
    'bewahrt Löschung und Upload unabhängig voneinander bis zum Analyseabschluss',
    (tester) async {
      final upload = Completer<http.Response>();
      var deletes = 0;
      var uploads = 0;
      var analysisPosts = 0;
      var gets = 0;
      var uploaded = false;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          gets++;
          return _json([
            // Auch die durch den Upload ausgelöste Neuladung enthält einen alten Datensatz.
            _row('target', 'done'),
            _row('other', 'uploaded'),
            if (uploaded)
              _row(
                'fresh',
                gets >= 4 ? 'done' : 'queued',
                currentAttempt: gets >= 4 ? null : 'upload-attempt',
                completedAttempt: gets >= 4 ? 'upload-attempt' : null,
              ),
          ]);
        }
        if (request.method == 'POST' && request.url.path == '/recordings') {
          uploads++;
          final response = await upload.future;
          uploaded = true;
          return response;
        }
        if (request.method == 'POST' && request.url.path.endsWith('/analyze')) {
          analysisPosts++;
          return _json({'analysis_attempt_id': 'unexpected-attempt'}, 202);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return http.Response('', 204);
        }
        return _json({}, 404);
      });

      await _withScreen(
        tester,
        client,
        () async {
          await tester.tap(find.text('Aufnahme hochladen'));
          await _flush(tester);
          expect(uploads, 1);
          expect(find.text('Wird hochgeladen...'), findsOneWidget);
          await _openDelete(tester, 'target');
          await _confirm(tester);
          expect(deletes, 1);
          expect(gets, 2);
          expect(find.text('target.wav'), findsNothing);
          expect(find.text('Wird hochgeladen...'), findsOneWidget);

          upload.complete(
            _json({
              'id': 'fresh',
              'status': 'uploaded',
              'analysis_status': 'queued',
              'analysis_attempt_id': 'upload-attempt',
            }, 201),
          );
          await _flush(tester);
          expect(gets, 3);
          expect(find.text('target.wav'), findsNothing);
          expect(find.text('fresh.wav'), findsOneWidget);
          expect(find.text('other.wav'), findsOneWidget);
          await _advance(tester, 2);
          expect(gets, 4);
          expect(_action('fresh', 'Ergebnisse anzeigen'), findsOneWidget);
          expect(find.text('target.wav'), findsNothing);
          expect(deletes, 1);
          expect(uploads, 1);
          expect(analysisPosts, 0);
        },
        upload: true,
        pending: [upload],
      );
    },
  );

  testWidgets(
    'zeigt bei 320 Pixeln alle drei Aktionen und den Löschdialog ohne Überlauf',
    (tester) async {
      _setSize(tester, 320, 1000);
      var deletes = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return _json(deletes == 0 ? [_row('target', 'failed')] : []);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/recordings/target') {
          deletes++;
          return http.Response('', 204);
        }
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        expect(_action('target', 'Löschen').hitTestable(), findsOneWidget);
        expect(
          _action('target', 'Ergebnisse anzeigen').hitTestable(),
          findsOneWidget,
        );
        expect(
          _action('target', 'Analyse wiederholen').hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await _openDelete(tester, 'target');
        expect(
          find.widgetWithText(TextButton, 'Abbrechen').hitTestable(),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Endgültig löschen').hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await _confirm(tester);
        expect(deletes, 1);
        expect(find.text('target.wav'), findsNothing);
        expect(find.text('Aufnahme gelöscht.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    },
  );
}
