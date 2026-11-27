// Prüft Bestandsanzeige, Tabellenspalten und Aufnahmeaktionen im
// Desktop-Layout.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/models/recording.dart';
import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/widgets/recording_list_item.dart';

const _localUploadTime = '2026-10-26T08:09:00';
const _formattedUploadTime = '26.10.2026 · 08:09';

// Erzeugt eine JSON-Aufnahme mit wählbaren Angaben für die Bestandsanzeige.
Map<String, dynamic> _jsonRow(
  String id, {
  String status = 'done',
  String? filename,
  String? uploadedAt = _localUploadTime,
}) => {
  'id': id,
  'filename': filename ?? '$id.wav',
  'status': status,
  'uploaded_at': uploadedAt,
};

// Wandelt eine Beispielzeile in das Recording-Objekt für die Desktopansicht um.
Recording _recording(
  String id, {
  String status = 'done',
  String? filename,
  String? uploadedAt = _localUploadTime,
}) => Recording.fromJson(
  _jsonRow(id, status: status, filename: filename, uploadedAt: uploadedAt),
);

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Sucht einen Tooltip, der den vorgegebenen Text enthält.
Finder _tooltipContaining(String value) => find.byWidgetPredicate((widget) {
  if (widget is! Tooltip) return false;
  final text = widget.message ?? widget.richMessage?.toPlainText() ?? '';
  return text.contains(value);
});

// Findet die beschriftete Aktion für die Prüfung ihrer Anzeige oder Bedienbarkeit.
Finder _action(String label) => find.widgetWithText(OutlinedButton, label);

// Legt die simulierte Fenstergröße für die Layoutprüfung fest.
void _viewport(WidgetTester tester, double width, {double height = 1000}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

// Baut eine Aufnahmezeile mit vorgegebenem Status und den zu prüfenden Aktionen.
RecordingListItem _tile(
  Recording recording, {
  bool starting = false,
  bool pending = false,
  bool deleting = false,
  VoidCallback? onStart,
  VoidCallback? onReanalyze,
  VoidCallback? onResults,
  VoidCallback? onDelete,
}) => RecordingListItem(
  recording: recording,
  isStartingAnalysis: starting,
  isAnalysisPending: pending,
  isDeleting: deleting,
  onStartAnalysis: onStart,
  onReanalyze: onReanalyze,
  onShowResults: onResults,
  onDelete: onDelete,
);

// Zeigt eine einzelne Aufnahmezeile bei der gewählten Breite und Schriftgröße zur Prüfung an.
Future<void> _withItem(
  WidgetTester tester,
  RecordingListItem item,
  Future<void> Function() check, {
  double width = 1440,
  double textScale = 1,
}) async {
  _viewport(tester, width);
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 1000),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(body: SingleChildScrollView(child: item)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }
}

// Baut die Aufnahmeansicht mit der simulierten API für den angegebenen Prüfabschnitt auf.
Future<void> _withScreen(
  WidgetTester tester,
  http.Client client,
  Future<void> Function() check, {
  double width = 1440,
  bool settle = true,
  List<Completer<http.Response>> pending = const [],
}) async {
  _viewport(tester, width);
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

// Die gleichen Aufnahmen müssen sich bei unterschiedlicher Fensterbreite und
// Schriftgröße bedienen lassen. Die Tests betrachten deshalb auch die Anordnung der Aktionen.
void main() {
  testWidgets(
    'Desktop zeigt echte Bestandszahl und ausgerichtete Metadatenspalten',
    (tester) async {
      final rows = [
        _jsonRow('a', filename: 'Amsel.wav'),
        _jsonRow(
          'b',
          status: 'failed',
          filename: 'Buchenwald.wav',
          uploadedAt: '2026-10-27T10:11:00',
        ),
      ];
      final client = MockClient((_) async => _json(rows));
      await _withScreen(tester, client, () async {
        expect(find.text('2 Aufnahmen'), findsOneWidget);
        for (final header in [
          'Datei',
          'Typ',
          'Hochgeladen',
          'Analysestatus',
          'Aktionen',
        ]) {
          expect(find.text(header), findsOneWidget);
        }
        expect(find.text(_formattedUploadTime), findsOneWidget);
        expect(find.text('27.10.2026 · 10:11'), findsOneWidget);
        expect(find.text('WAV'), findsNWidgets(2));
        expect(find.text('Abgeschlossen'), findsOneWidget);
        expect(find.text('Fehlgeschlagen'), findsOneWidget);
        expect(find.byType(ListTile), findsNWidgets(2));
        expect(
          find.widgetWithText(FloatingActionButton, 'Aufnahme hochladen'),
          findsOneWidget,
        );

        final headers = [
          for (final label in [
            'Datei',
            'Typ',
            'Hochgeladen',
            'Analysestatus',
            'Aktionen',
          ])
            tester.getRect(find.text(label)),
        ];
        for (var index = 1; index < headers.length; index++) {
          expect(headers[index].left, greaterThan(headers[index - 1].left));
        }
        final firstRowCells = [
          tester.getRect(find.text('Amsel.wav')),
          tester.getRect(find.text('WAV').at(0)),
          tester.getRect(find.text(_formattedUploadTime)),
          tester.getRect(find.text('Abgeschlossen')),
          tester.getRect(_action('Ergebnisse anzeigen').at(0)),
        ];
        final secondRowCells = [
          tester.getRect(find.text('Buchenwald.wav')),
          tester.getRect(find.text('WAV').at(1)),
          tester.getRect(find.text('27.10.2026 · 10:11')),
          tester.getRect(find.text('Fehlgeschlagen')),
          tester.getRect(_action('Ergebnisse anzeigen').at(1)),
        ];
        for (var index = 0; index < firstRowCells.length; index++) {
          expect(
            firstRowCells[index].left,
            closeTo(secondRowCells[index].left, 2),
          );
          expect(
            firstRowCells[index].left,
            closeTo(headers[index].left, index == 0 ? 64 : 24),
          );
        }
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'geladener leerer Bestand zeigt echte Null und den vorhandenen Leerhinweis',
    (tester) async {
      final client = MockClient((_) async => _json([]));
      await _withScreen(tester, client, () async {
        expect(find.text('0 Aufnahmen'), findsOneWidget);
        expect(find.text('Noch keine Aufnahmen vorhanden.'), findsOneWidget);
        expect(find.text('1 Aufnahme'), findsNothing);
        expect(find.byType(ListTile), findsNothing);
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'Anfangsladen und Fehler erfinden keine Null bevor Retry eine Aufnahme liefert',
    (tester) async {
      final initial = Completer<http.Response>();
      final retry = Completer<http.Response>();
      var gets = 0;
      final client = MockClient((_) async {
        gets++;
        return gets == 1 ? initial.future : retry.future;
      });
      await _withScreen(
        tester,
        client,
        () async {
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(find.text('0 Aufnahmen'), findsNothing);
          initial.complete(_json({'detail': 'offline'}, 500));
          await tester.pumpAndSettle();
          expect(
            find.text('Aufnahmen konnten nicht geladen werden.'),
            findsOneWidget,
          );
          expect(find.text('0 Aufnahmen'), findsNothing);
          await tester.tap(_action('Erneut versuchen'));
          await _flush(tester);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(find.text('0 Aufnahmen'), findsNothing);
          retry.complete(_json([_jsonRow('a')]));
          await tester.pumpAndSettle();
          expect(find.text('1 Aufnahme'), findsOneWidget);
          expect(find.text('a.wav'), findsOneWidget);
          expect(gets, 2);
        },
        settle: false,
        pending: [initial, retry],
      );
    },
  );

  testWidgets(
    'Aufnahme zeigt WAV, lokale Uploadzeit und ihre bestehenden Start- und Loeschaktionen',
    (tester) async {
      var starts = 0;
      var deletes = 0;
      await _withItem(
        tester,
        _tile(
          _recording('a', status: 'uploaded'),
          onStart: () => starts++,
          onDelete: () => deletes++,
        ),
        () async {
          expect(find.text('WAV'), findsOneWidget);
          expect(find.text(_formattedUploadTime), findsOneWidget);
          expect(find.text('Hochgeladen'), findsOneWidget);
          expect(find.byType(ListTile), findsOneWidget);
          await tester.tap(_action('Analyse starten'));
          await tester.tap(_action('Löschen'));
          expect(starts, 1);
          expect(deletes, 1);
          expect(tester.takeException(), isNull);
        },
      );
    },
  );

  testWidgets('fehlende Uploadzeit wird ohne Ersatzdatum kenntlich gemacht', (
    tester,
  ) async {
    await _withItem(tester, _tile(_recording('a', uploadedAt: null)), () async {
      expect(find.text('Zeitpunkt unbekannt'), findsOneWidget);
      expect(find.text(_formattedUploadTime), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets(
    '320 Pixel behalten langen Dateinamen im Tooltip und alle Aktionen bedienbar',
    (tester) async {
      const filename =
          'Auenwald_Nord_Kamerastandort_03_Vogelstimmen_Fruehling_2026_10_26_sehr_lange_aufnahme.wav';
      var results = 0;
      var reanalyses = 0;
      var deletes = 0;
      await _withItem(
        tester,
        _tile(
          _recording('a', status: 'failed', filename: filename),
          onResults: () => results++,
          onReanalyze: () => reanalyses++,
          onDelete: () => deletes++,
        ),
        () async {
          final tooltip = _tooltipContaining(filename);
          expect(tooltip, findsOneWidget);
          for (final label in [
            'Ergebnisse anzeigen',
            'Analyse wiederholen',
            'Löschen',
          ]) {
            final button = _action(label);
            expect(button, findsOneWidget);
            await tester.ensureVisible(button);
            await tester.tap(button);
            final rect = tester.getRect(button);
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(320));
          }
          expect(results, 1);
          expect(reanalyses, 1);
          expect(deletes, 1);
          tester.state<TooltipState>(tooltip).ensureTooltipVisible();
          await tester.pumpAndSettle();
          expect(find.text(filename), findsWidgets);
          expect(tester.takeException(), isNull);
        },
        width: 320,
      );
    },
  );

  testWidgets(
    'bekannte Statuswerte erhalten ihre lesbaren Labels ohne Zeilenspinner',
    (tester) async {
      final labels = {
        'uploaded': 'Hochgeladen',
        'queued': 'Eingereiht',
        'processing': 'In Analyse',
        'done': 'Abgeschlossen',
        'failed': 'Fehlgeschlagen',
      };
      for (final entry in labels.entries) {
        await _withItem(
          tester,
          _tile(_recording('a', status: entry.key)),
          () async {
            expect(find.text(entry.value), findsOneWidget);
            expect(find.byType(CircularProgressIndicator), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
    },
  );

  testWidgets(
    'unbekannter Status zeigt neutrales Label und vollstaendigen Rohwert nur im Tooltip',
    (tester) async {
      const raw = 'future_backend_status_mit_ungekuerzter_Beschreibung';
      await _withItem(tester, _tile(_recording('a', status: raw)), () async {
        expect(find.text('Unbekannter Status'), findsOneWidget);
        expect(find.text(raw), findsNothing);
        expect(_tooltipContaining(raw), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'HTTP-Start ueberlagert done und failed ohne fruehere Ergebnisse zu sperren',
    (tester) async {
      for (final status in ['done', 'failed']) {
        var results = 0;
        await _withItem(
          tester,
          _tile(
            _recording('a', status: status),
            starting: true,
            pending: true,
            onResults: () => results++,
          ),
          () async {
            expect(find.text('Analyse wird angefordert'), findsOneWidget);
            expect(
              _action('Wird angefordert...'),
              status == 'failed' ? findsOneWidget : findsNothing,
            );
            final resultsButton = _action('Ergebnisse anzeigen');
            expect(
              tester.widget<OutlinedButton>(resultsButton).onPressed,
              isNotNull,
            );
            await tester.tap(resultsButton);
            expect(results, 1);
            expect(find.byType(CircularProgressIndicator), findsNothing);
          },
        );
      }
    },
  );

  testWidgets(
    'Pending ueberlagert abgeschlossene Zustaende und laesst Ergebnisse erreichbar',
    (tester) async {
      for (final status in ['done', 'failed']) {
        var results = 0;
        await _withItem(
          tester,
          _tile(
            _recording('a', status: status),
            pending: true,
            onResults: () => results++,
          ),
          () async {
            expect(find.text('Analyse angefordert'), findsOneWidget);
            expect(
              find.text(status == 'done' ? 'Abgeschlossen' : 'Fehlgeschlagen'),
              findsNothing,
            );
            await tester.tap(_action('Ergebnisse anzeigen'));
            expect(results, 1);
          },
        );
      }
    },
  );

  testWidgets(
    'uploaded mit lokalem Pending zeigt Eingereiht statt Hochgeladen',
    (tester) async {
      await _withItem(
        tester,
        _tile(_recording('a', status: 'uploaded'), pending: true),
        () async {
          expect(find.text('Eingereiht'), findsOneWidget);
          expect(find.text('Hochgeladen'), findsNothing);
          expect(_action('Analyse starten'), findsNothing);
        },
      );
    },
  );

  testWidgets(
    'Startauftrag hat auch vor processing den hoechsten Statusvorrang',
    (tester) async {
      await _withItem(
        tester,
        _tile(
          _recording('a', status: 'processing'),
          starting: true,
          pending: true,
        ),
        () async {
          expect(find.text('Analyse wird angefordert'), findsOneWidget);
          expect(find.text('In Analyse'), findsNothing);
        },
      );
    },
  );

  testWidgets(
    'Loeschen sperrt alle eigenen Aktionen mit unveraenderter Beschaeftigt-Beschriftung',
    (tester) async {
      await _withItem(
        tester,
        _tile(
          _recording('a', status: 'failed'),
          deleting: true,
          onResults: () {},
          onReanalyze: () {},
          onDelete: () {},
        ),
        () async {
          for (final label in [
            'Ergebnisse anzeigen',
            'Analyse wiederholen',
            'Wird gelöscht...',
          ]) {
            final button = _action(label);
            expect(button, findsOneWidget);
            expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
          }
          expect(tester.takeException(), isNull);
        },
      );
    },
  );

  testWidgets(
    'grosse Textskalierung behaelt Metadaten und Aktionen ohne horizontalen Overflow',
    (tester) async {
      await _withItem(
        tester,
        _tile(
          _recording(
            'a',
            status: 'failed',
            filename: 'Lange_Dateiinformation_Vogelstimmen.wav',
          ),
          onResults: () {},
          onReanalyze: () {},
          onDelete: () {},
        ),
        () async {
          expect(find.text('WAV'), findsOneWidget);
          expect(find.text(_formattedUploadTime), findsOneWidget);
          for (final label in [
            'Ergebnisse anzeigen',
            'Analyse wiederholen',
            'Löschen',
          ]) {
            final button = _action(label);
            expect(button, findsOneWidget);
            await tester.ensureVisible(button);
            expect(tester.getRect(button).left, greaterThanOrEqualTo(0));
            expect(tester.getRect(button).right, lessThanOrEqualTo(1440));
          }
          expect(tester.takeException(), isNull);
        },
        textScale: 2,
      );
    },
  );
}
