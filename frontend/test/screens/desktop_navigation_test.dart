// Prüft den Erhalt der Datenansicht und ihrer laufenden Aktionen beim
// Bereichswechsel.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

const _chatPlaceholder = 'Der Chat ist noch nicht verfügbar.';
const _chatScope = 'Fragen zu allen Gebieten und verfügbaren Daten.';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Erzeugt eine Beispielzeile für die Aufnahmenliste, deren Status der Test vorgibt.
Map<String, dynamic> _row(
  String status, {
  String filename = 'forest.wav',
  String? currentAttempt,
  String? completedAttempt,
}) => {
  'id': 'recording',
  'filename': filename,
  'status': status,
  'current_analysis_attempt_id': currentAttempt,
  'last_completed_analysis_attempt_id': completedAttempt,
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

// Wählt den gewünschten Bereich über die sichtbare Navigation aus.
Future<void> _selectSection(WidgetTester tester, String label) async {
  final section = find.widgetWithText(TextButton, label);
  expect(section, findsOneWidget);
  await tester.tap(section);
  await _flush(tester);
}

// Baut die Aufnahmeansicht mit der simulierten API für den angegebenen Prüfabschnitt auf.
Future<void> _withScreen(
  WidgetTester tester,
  http.Client client,
  Future<void> Function() check, {
  PickAudioFile? pickAudioFile,
  bool settleInitial = true,
  Future<void> Function()? finishRequests,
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
          pickAudioFile: pickAudioFile,
        ),
      ),
    );
    if (settleInitial) {
      await tester.pumpAndSettle(
        const Duration(milliseconds: 10),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 1),
      );
    } else {
      await _flush(tester);
    }
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    // Auch bei einem roten Tab-Assert bleiben keine HTTP-Timeout-Timer offen.
    if (finishRequests != null) await finishRequests();
    await _flush(tester);
    client.close();
  }
}

// Chat und Datenbestand teilen sich das App-Gerüst. Beim Tabwechsel soll der
// bereits laufende Listenabruf weiterhin die ursprüngliche Datenansicht erreichen.
void main() {
  testWidgets(
    'wechselt zwischen Datenbestand und ehrlichem Chatplatzhalter ohne Neuladen',
    (tester) async {
      var listRequests = 0;
      var unexpectedRequests = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          listRequests++;
          return _json([_row('uploaded')]);
        }
        unexpectedRequests++;
        return _json({}, 404);
      });

      await _withScreen(tester, client, () async {
        expect(find.widgetWithText(TextButton, 'Datenbestand'), findsOneWidget);
        expect(find.text('forest.wav'), findsOneWidget);
        expect(find.text(_chatPlaceholder), findsNothing);
        expect(listRequests, 1);

        await _selectSection(tester, 'Chat');
        expect(find.text(_chatPlaceholder), findsOneWidget);
        expect(find.text(_chatScope), findsOneWidget);
        expect(find.text('forest.wav'), findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(listRequests, 1);

        await _selectSection(tester, 'Datenbestand');
        expect(find.text('forest.wav'), findsOneWidget);
        expect(find.text('Analyse starten'), findsOneWidget);
        expect(find.text(_chatPlaceholder), findsNothing);
        expect(
          listRequests,
          1,
          reason: 'Ein Tabwechsel darf keinen neuen Listenabruf starten.',
        );
        expect(
          unexpectedRequests,
          0,
          reason: 'Der Platzhalter benötigt keine Chat-API.',
        );
      });
    },
  );

  for (final initialStatus in ['queued', 'processing']) {
    testWidgets(
      'beobachtet einen $initialStatus-Auftrag auch im Chat bis zum Abschluss',
      (tester) async {
        var listRequests = 0;
        var unexpectedRequests = 0;
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            listRequests++;
            return _json([
              _row(
                listRequests < 3 ? initialStatus : 'done',
                currentAttempt: listRequests < 3 ? 'active-attempt' : null,
                // Während des laufenden Auftrags bleibt der alte Abschluss erhalten.
                completedAttempt: listRequests < 3
                    ? 'old-attempt'
                    : 'active-attempt',
              ),
            ]);
          }
          unexpectedRequests++;
          return _json({}, 404);
        });

        await _withScreen(tester, client, () async {
          expect(find.text('forest.wav'), findsOneWidget);
          expect(
            find.text(initialStatus == 'queued' ? 'Eingereiht' : 'In Analyse'),
            findsOneWidget,
          );
          await _selectSection(tester, 'Chat');

          await _tick(tester);
          expect(listRequests, 2);
          expect(find.text(_chatPlaceholder), findsOneWidget);
          await _tick(tester);
          expect(
            listRequests,
            3,
            reason: 'Ein alter Abschluss darf die Beobachtung nicht beenden.',
          );
          expect(find.text(_chatPlaceholder), findsOneWidget);

          await _selectSection(tester, 'Datenbestand');
          expect(find.text('forest.wav'), findsOneWidget);
          expect(find.text('Abgeschlossen'), findsOneWidget);
          expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
          expect(find.text('Erneut analysieren'), findsNothing);
          expect(find.text('Analyse wiederholen'), findsNothing);
          expect(listRequests, 3);

          await _tick(tester, 6);
          expect(
            listRequests,
            3,
            reason:
                'Nach Abschluss des beobachteten Versuchs endet das Polling.',
          );
          expect(
            unexpectedRequests,
            0,
            reason: 'Der Tabwechsel startet keinen weiteren Analyseauftrag.',
          );
        });
      },
    );
  }

  testWidgets(
    'bewahrt die Uploadsperre bei Tabwechseln und beobachtet den Upload ohne zweiten POST',
    (tester) async {
      final uploadResponse = Completer<http.Response>();
      var uploaded = false;
      var pickerCalls = 0;
      var uploads = 0;
      var analysisPosts = 0;
      var listRequests = 0;
      var unexpectedRequests = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/recordings') {
          uploads++;
          final response = await uploadResponse.future;
          uploaded = true;
          return response;
        }
        if (request.method == 'POST' && request.url.path.endsWith('/analyze')) {
          analysisPosts++;
          return _json({'analysis_attempt_id': 'unexpected-attempt'}, 202);
        }
        if (request.method == 'GET' && request.url.path == '/recordings') {
          listRequests++;
          return _json(
            uploaded
                ? [
                    _row(
                      listRequests >= 3 ? 'done' : 'queued',
                      currentAttempt: listRequests >= 3 ? null : 'upload-attempt',
                      completedAttempt: listRequests >= 3
                          ? 'upload-attempt'
                          : null,
                    ),
                  ]
                : [],
          );
        }
        unexpectedRequests++;
        return _json({}, 404);
      });

      await _withScreen(
        tester,
        client,
        () async {
          await tester.tap(find.text('Aufnahme hochladen'));
          await _flush(tester);
          expect(uploads, 1);
          expect(pickerCalls, 1);
          expect(find.text('Wird hochgeladen...'), findsOneWidget);

          await _selectSection(tester, 'Chat');
          await _selectSection(tester, 'Datenbestand');
          final uploadButton = find.widgetWithText(
            FloatingActionButton,
            'Wird hochgeladen...',
          );
          expect(uploadButton, findsOneWidget);
          expect(
            tester.widget<FloatingActionButton>(uploadButton).onPressed,
            isNull,
          );
          await tester.tap(uploadButton);
          await _flush(tester);
          expect(uploads, 1);
          expect(pickerCalls, 1);
          expect(listRequests, 1);

          await _selectSection(tester, 'Chat');
          uploadResponse.complete(
            _json({
              'id': 'recording',
              'status': 'uploaded',
              'analysis_status': 'queued',
              'analysis_attempt_id': 'upload-attempt',
            }, 201),
          );
          await _flush(tester);
          expect(listRequests, 2);
          expect(find.text(_chatPlaceholder), findsOneWidget);

          await _tick(tester);
          expect(listRequests, 3);
          await _selectSection(tester, 'Datenbestand');
          expect(find.text('forest.wav'), findsOneWidget);
          expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
          expect(find.text('Wird hochgeladen...'), findsNothing);
          expect(find.text('Aufnahme hochladen'), findsOneWidget);
          expect(uploads, 1);
          expect(pickerCalls, 1);
          expect(analysisPosts, 0);
          expect(unexpectedRequests, 0);
          await _tick(tester, 6);
          expect(listRequests, 3);
        },
        pickAudioFile: () async {
          pickerCalls++;
          return (
            filename: 'forest.wav',
            bytes: utf8.encode('TEST_AUDIO_CONTENT'),
          );
        },
        finishRequests: () async {
          if (!uploadResponse.isCompleted) {
            uploadResponse.complete(_json({}, 500));
          }
        },
      );
    },
  );

  testWidgets(
    'übernimmt einen verspäteten ersten Listenabruf über einen Tabwechsel genau einmal',
    (tester) async {
      final initialResponse = Completer<http.Response>();
      var listRequests = 0;
      var unexpectedRequests = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          listRequests++;
          return initialResponse.future;
        }
        unexpectedRequests++;
        return _json({}, 404);
      });

      await _withScreen(
        tester,
        client,
        () async {
          expect(listRequests, 1);
          await _selectSection(tester, 'Chat');
          expect(find.text(_chatPlaceholder), findsOneWidget);
          initialResponse.complete(
            _json([_row('uploaded', filename: 'late.wav')]),
          );
          await _flush(tester);
          expect(find.text(_chatPlaceholder), findsOneWidget);
          expect(find.text('late.wav'), findsNothing);

          await _selectSection(tester, 'Datenbestand');
          expect(find.text('late.wav'), findsOneWidget);
          expect(find.text('Analyse starten'), findsOneWidget);
          expect(listRequests, 1);
          await _tick(tester, 6);
          expect(listRequests, 1);
          expect(unexpectedRequests, 0);
          expect(tester.takeException(), isNull);
        },
        settleInitial: false,
        finishRequests: () async {
          if (!initialResponse.isCompleted) initialResponse.complete(_json([]));
        },
      );
    },
  );

  for (final width in [1440.0, 320.0]) {
    testWidgets(
      'zeigt Navigation und beide Aufnahmeaktionen bei ${width.toInt()} Pixeln ohne Überlauf',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final recordingsResponse = Completer<http.Response>();
        final client = MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/recordings');
          return recordingsResponse.future;
        });

        await _withScreen(
          tester,
          client,
          () async {
            final chat = find.widgetWithText(TextButton, 'Chat');
            final data = find.widgetWithText(TextButton, 'Datenbestand');
            expect(chat.hitTestable(), findsOneWidget);
            expect(data.hitTestable(), findsOneWidget);
            expect(
              tester.getCenter(chat).dy,
              closeTo(tester.getCenter(data).dy, 1),
            );

            // Zuerst die Navigation prüfen; erst danach die fertige Zeile rendern.
            recordingsResponse.complete(
              _json([
                _row(
                  'done',
                  filename:
                      'waldgebiet_nord_2026-10-27_morgendliche_aufnahme.wav',
                ),
              ]),
            );
            await _flush(tester);
            expect(
              find.text('Ergebnisse anzeigen').hitTestable(),
              findsOneWidget,
            );
            expect(
              find.text('Erneut analysieren').hitTestable(),
              findsNothing,
            );
            expect(tester.takeException(), isNull);

            await _selectSection(tester, 'Chat');
            expect(find.text(_chatPlaceholder), findsOneWidget);
            expect(find.text(_chatScope), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
          settleInitial: false,
          finishRequests: () async {
            if (!recordingsResponse.isCompleted) {
              recordingsResponse.complete(_json([]));
            }
          },
        );
      },
    );
  }
}
