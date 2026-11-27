// Prüft, ob Liste und Scrollposition beim Nachladen nach einem Upload erhalten
// bleiben.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';

const _refreshError =
    'Aufnahmen konnten nicht aktualisiert werden. '
    'Die angezeigten Daten können veraltet sein.';
const _listTimeout =
    'Zeitüberschreitung beim Laden der Aufnahmen. '
    'Bitte prüfe die Verbindung zum Backend.';
const _uploadTimeout =
    'Zeitüberschreitung beim Upload. Die Aufnahme könnte '
    'bereits gespeichert sein. Prüfe die Aufnahmenliste, bevor du sie erneut hochlädst.';

// Erzeugt eine fertig analysierte Aufnahme für die simulierte Bestandsliste.
Map<String, dynamic> _row(String id) => {
  'id': id,
  'filename': '$id.wav',
  'status': 'done',
  'uploaded_at': '2026-10-26T08:09:00',
};

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object value, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Die hier verwendete kompatible Uploadantwort startet keine Statusbeobachtung.
// Diese Tests prüfen den anschließenden Listenabruf, nicht das Analyse-Polling.
http.Response _uploaded() => _json({'id': 'fresh', 'status': 'uploaded'}, 201);

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

// Rückt die simulierte Uhr vor und verarbeitet die dadurch ausgelösten UI-Aktualisierungen.
Future<void> _advance(WidgetTester tester, int seconds) async {
  await tester.pump(Duration(seconds: seconds));
  await _flush(tester);
}

// Löst den Upload über die sichtbare Schaltfläche aus und verarbeitet die erste UI-Reaktion.
Future<void> _upload(WidgetTester tester) async {
  await tester.tap(
    find.widgetWithText(FloatingActionButton, 'Aufnahme hochladen'),
  );
  await _flush(tester);
}

// Baut die Aufnahmeansicht mit der simulierten API für den angegebenen Prüfabschnitt auf.
Future<void> _withScreen(
  WidgetTester tester,
  http.Client client,
  Future<void> Function() check, {
  bool settle = true,
  VoidCallback? onPick,
  List<Completer<http.Response>> pending = const [],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          api: RecordingsApi(client: client),
          pickAudioFile: () async {
            onPick?.call();
            return (
              filename: 'fresh.wav',
              bytes: utf8.encode('TEST_AUDIO_CONTENT'),
            );
          },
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

// Das Nachladen nach einem Upload läuft bei sichtbarem Bestand im Hintergrund.
// Der bisherige Inhalt soll währenddessen benutzbar bleiben und später durch die neue Liste ersetzt werden.
void main() {
  testWidgets(
    'behält beim Upload-Nachladen Bestand und Scrollposition bis neue Daten eintreffen',
    (tester) async {
      final refresh = Completer<http.Response>();
      final rows = [
        for (var index = 0; index < 40; index++)
          _row('Aufnahme_${index.toString().padLeft(2, '0')}'),
      ];
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          return gets == 1 ? _json(rows) : refresh.future;
        }
        if (request.method == 'POST') {
          posts++;
          return _uploaded();
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        final list = find.byType(ListView);
        final scrollable = find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        );
        await tester.drag(list, const Offset(0, -350));
        await tester.pumpAndSettle();
        final position = tester.state<ScrollableState>(scrollable).position;
        final offset = position.pixels;
        expect(offset, greaterThan(0));

        await _upload(tester);
        expect(gets, 2);
        expect(posts, 1);
        expect(find.text('40 Aufnahmen'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(list, findsOneWidget);
        expect(
          tester.state<ScrollableState>(scrollable).position.pixels,
          closeTo(offset, .01),
        );

        refresh.complete(_json([_row('fresh'), ...rows]));
        await tester.pumpAndSettle();
        expect(find.text('41 Aufnahmen'), findsOneWidget);
        expect(
          tester.state<ScrollableState>(scrollable).position.pixels,
          closeTo(offset, .01),
        );
        position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(find.text('fresh.wav'), findsOneWidget);
        expect(gets, 2);
        expect(posts, 1);
        expect(tester.takeException(), isNull);
      }, pending: [refresh]);
    },
  );

  testWidgets(
    'behält den bekannten leeren Bestand während des Upload-Nachladens sichtbar',
    (tester) async {
      final refresh = Completer<http.Response>();
      var gets = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          return gets == 1 ? _json([]) : refresh.future;
        }
        if (request.method == 'POST') return _uploaded();
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _upload(tester);
        expect(gets, 2);
        expect(find.text('0 Aufnahmen'), findsOneWidget);
        expect(find.text('Noch keine Aufnahmen vorhanden.'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        refresh.complete(_json([_row('fresh')]));
        await tester.pumpAndSettle();
        expect(find.text('1 Aufnahme'), findsOneWidget);
        expect(find.text('fresh.wav'), findsOneWidget);
        expect(find.text('Noch keine Aufnahmen vorhanden.'), findsNothing);
      }, pending: [refresh]);
    },
  );

  testWidgets(
    'bewahrt bei HTTP-Fehler Daten und wiederholt über die Meldung nur den Listen-GET',
    (tester) async {
      final refresh = Completer<http.Response>();
      final retry = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      var selections = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          if (gets == 1) return _json([_row('old')]);
          return gets == 2 ? refresh.future : retry.future;
        }
        if (request.method == 'POST') {
          posts++;
          return _uploaded();
        }
        return _json({}, 404);
      });
      await _withScreen(
        tester,
        client,
        () async {
          await _upload(tester);
          refresh.complete(_json({'detail': 'offline'}, 500));
          await tester.pumpAndSettle();
          expect(find.text('old.wav'), findsOneWidget);
          expect(find.text('1 Aufnahme'), findsOneWidget);
          expect(find.text(_refreshError), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          final action = find.widgetWithText(
            SnackBarAction,
            'Erneut versuchen',
          );
          expect(action, findsOneWidget);
          await tester.tap(action);
          await _flush(tester);
          expect(gets, 3);
          expect(posts, 1);
          expect(find.text('old.wav'), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          retry.complete(_json([_row('old'), _row('fresh')]));
          await tester.pumpAndSettle();
          expect(find.text('2 Aufnahmen'), findsOneWidget);
          expect(find.text('fresh.wav'), findsOneWidget);
          expect(find.text(_refreshError), findsNothing);
          expect(gets, 3);
          expect(posts, 1);
          expect(selections, 1);
        },
        onPick: () => selections++,
        pending: [refresh, retry],
      );
    },
  );

  testWidgets(
    'behält bei Listen-Timeout Daten und zeigt die vorhandene Zeitlimitmeldung mit Wiederholen',
    (tester) async {
      final refresh = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          return gets == 1 ? _json([_row('old')]) : refresh.future;
        }
        if (request.method == 'POST') {
          posts++;
          return _uploaded();
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _upload(tester);
        await _advance(tester, 10);
        await tester.pumpAndSettle();
        expect(find.text('old.wav'), findsOneWidget);
        expect(find.text(_listTimeout), findsOneWidget);
        expect(
          find.widgetWithText(SnackBarAction, 'Erneut versuchen'),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(gets, 2);
        expect(posts, 1);
        refresh.complete(_json([_row('unexpected-late')]));
        await _flush(tester);
        expect(find.text('unexpected-late.wav'), findsNothing);
        expect(find.text('old.wav'), findsOneWidget);
      }, pending: [refresh]);
    },
  );

  testWidgets(
    'behält nach Upload-Timeout alte Daten während der kontrollierenden Listenabfrage',
    (tester) async {
      final upload = Completer<http.Response>();
      final refresh = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          return gets == 1 ? _json([_row('old')]) : refresh.future;
        }
        if (request.method == 'POST') {
          posts++;
          return upload.future;
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _upload(tester);
        expect(find.text('Wird hochgeladen...'), findsOneWidget);
        await _advance(tester, 60);
        expect(gets, 2);
        expect(posts, 1);
        expect(find.text(_uploadTimeout), findsOneWidget);
        expect(find.text('old.wav'), findsOneWidget);
        expect(find.text('1 Aufnahme'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          tester
              .widget<FloatingActionButton>(find.byType(FloatingActionButton))
              .onPressed,
          isNotNull,
        );
        refresh.complete(_json([_row('old'), _row('fresh')]));
        await tester.pumpAndSettle();
        expect(find.text('fresh.wav'), findsOneWidget);
        expect(find.text('2 Aufnahmen'), findsOneWidget);
        expect(posts, 1);
      }, pending: [upload, refresh]);
    },
  );

  testWidgets(
    'liest nach Upload während des Anfangsladens erneut und ignoriert die ältere Anfangsantwort',
    (tester) async {
      final initial = Completer<http.Response>();
      final refresh = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          return gets == 1 ? initial.future : refresh.future;
        }
        if (request.method == 'POST') {
          posts++;
          return _uploaded();
        }
        return _json({}, 404);
      });
      await _withScreen(
        tester,
        client,
        () async {
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          await _upload(tester);
          expect(gets, 2);
          expect(posts, 1);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          initial.complete(_json([_row('obsolete')]));
          await _flush(tester);
          expect(find.text('obsolete.wav'), findsNothing);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          refresh.complete(_json([_row('fresh')]));
          await tester.pumpAndSettle();
          expect(find.text('fresh.wav'), findsOneWidget);
          expect(find.text('1 Aufnahme'), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(gets, 2);
        },
        settle: false,
        pending: [initial, refresh],
      );
    },
  );

  testWidgets(
    'ignoriert den verspäteten Fehler einer durch neueren Upload überholten Abfrage',
    (tester) async {
      final oldRefresh = Completer<http.Response>();
      final newRefresh = Completer<http.Response>();
      var gets = 0;
      var posts = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          gets++;
          if (gets == 1) return _json([_row('old')]);
          return gets == 2 ? oldRefresh.future : newRefresh.future;
        }
        if (request.method == 'POST') {
          posts++;
          return _uploaded();
        }
        return _json({}, 404);
      });
      await _withScreen(tester, client, () async {
        await _upload(tester);
        await _upload(tester);
        expect(gets, 3);
        expect(posts, 2);
        newRefresh.complete(_json([_row('latest')]));
        await tester.pumpAndSettle();
        expect(find.text('latest.wav'), findsOneWidget);
        oldRefresh.complete(_json({'detail': 'obsolete failure'}, 500));
        await tester.pumpAndSettle();
        expect(find.text('latest.wav'), findsOneWidget);
        expect(find.text(_refreshError), findsNothing);
        expect(
          find.text('Aufnahmen konnten nicht geladen werden.'),
          findsNothing,
        );
        expect(find.byType(SnackBar), findsNothing);
        expect(gets, 3);
        expect(posts, 2);
        expect(tester.takeException(), isNull);
      }, pending: [oldRefresh, newRefresh]);
    },
  );
}
