// Prüft, wie die Datenansicht bei überlappenden Listenabrufen veraltete
// Antworten erkennt.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

const _refreshError =
    'Aufnahmen konnten nicht aktualisiert werden. '
    'Die angezeigten Daten können veraltet sein.';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Baut eine JSON-Aufnahme mit dem passenden Status für die simulierte Listenantwort.
Map<String, dynamic> _recording(String id, String status) => {
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'current_analysis_attempt_id': status == 'queued' || status == 'processing'
      ? 'attempt-$id'
      : null,
  'last_completed_analysis_attempt_id': status == 'done' ? 'attempt-$id' : null,
};

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  // Mehrere Frames lassen auch einen neuen FutureBuilder fertig aufbauen.
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump();
  }
}

// Lässt ausstehende Animationen und Bildschirmaktualisierungen bis zum Stillstand laufen.
Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle(
  const Duration(milliseconds: 10),
  EnginePhase.sendSemanticsUpdate,
  const Duration(seconds: 1),
);

// Rückt die simulierte Uhr vor und verarbeitet die dadurch ausgelösten UI-Aktualisierungen.
Future<void> _advance(WidgetTester tester, int seconds) async {
  await tester.pump(Duration(seconds: seconds));
  await _flush(tester);
}

// Findet den beschrifteten Aktionsknopf in der Zeile der angegebenen Aufnahme.
Finder _button(String id, String label) => find.descendant(
  of: find.ancestor(of: find.text('$id.wav'), matching: find.byType(ListTile)),
  matching: find.widgetWithText(OutlinedButton, label),
);

// GET 1: Anfangsliste. GET 2: verzögerter alter Poll.
// GET 3: neuerer Abruf nach Upload. GET 4: nächster aktueller Poll.
/// Liefert gezielt verspätete und aktuelle HTTP-Antworten für den
/// Reihenfolgetest.
class _Backend {
  final olderPoll = Completer<http.Response>();
  final Completer<http.Response>? reload;
  final Completer<http.Response>? recovery;
  final bool includeC;
  late final MockClient client;
  var gets = 0;
  var uploadPosts = 0;
  var analysisPosts = 0;
  String? lastAnalysisPath;

  // Verbindet den simulierten HTTP-Client mit den steuerbaren Antworten des Test-Backends.
  _Backend({this.reload, this.recovery, this.includeC = false}) {
    client = MockClient(_handle);
  }

  // Erstellt eine neuere Listenansicht mit den für den Test vorgesehenen Aufnahmestatus.
  List<Map<String, dynamic>> freshRows({bool completed = false}) => [
    _recording('a', 'done'),
    _recording('b', completed ? 'done' : 'queued'),
    if (includeC) _recording('c', 'failed'),
  ];

  // Ordnet den eingehenden Testanfragen passende oder bewusst verzögerte HTTP-Antworten zu.
  Future<http.Response> _handle(http.Request request) async {
    if (request.method == 'GET' && request.url.path == '/recordings') {
      gets++;
      if (gets == 1) {
        return _json([
          _recording('a', 'queued'),
          if (includeC) _recording('c', 'failed'),
        ]);
      }
      if (gets == 2) return olderPoll.future;
      if (gets == 3) {
        if (reload != null) return reload!.future;
        return _json(freshRows());
      }
      if (recovery != null) return recovery!.future;
      return _json(freshRows(completed: true));
    }
    if (request.method == 'POST' && request.url.path == '/recordings') {
      uploadPosts++;
      return _json({
        'id': 'b',
        'status': 'uploaded',
        'analysis_status': 'queued',
        'analysis_attempt_id': 'attempt-b',
      }, 201);
    }
    if (request.method == 'POST') {
      analysisPosts++;
      lastAnalysisPath = request.url.path;
      return _json({'analysis_attempt_id': 'next-attempt'}, 202);
    }
    return _json({}, 404);
  }
}

// Baut die Ansicht so auf, dass mehrere Listenabrufe für die Reihenfolgeprüfung offen bleiben
// können.
Future<void> _withOverlappingLoads(
  WidgetTester tester,
  _Backend backend,
  Future<void> Function() check, {
  bool settleReload = true,
}) async {
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: RecordingsScreen(
          api: RecordingsApi(client: backend.client),
          analysisApi: AnalysisApi(
            client: backend.client,
            baseUrl: Uri.parse('http://127.0.0.1:8000'),
          ),
          pickAudioFile: () async =>
              (filename: 'b.wav', bytes: utf8.encode('TEST_AUDIO_CONTENT')),
        ),
      ),
    );
    await _settle(tester);
    expect(backend.gets, 1);
    expect(find.text('a.wav'), findsOneWidget);

    await _advance(tester, 2);
    expect(backend.gets, 2);
    expect(backend.olderPoll.isCompleted, isFalse);

    await tester.tap(find.text('Aufnahme hochladen'));
    if (settleReload) {
      await _settle(tester);
    } else {
      await _flush(tester);
    }
    expect(backend.gets, 3);
    expect(backend.uploadPosts, 1);
    expect(backend.analysisPosts, 0);
    await check();
  } finally {
    await tester.pumpWidget(const SizedBox());
    if (!backend.olderPoll.isCompleted) {
      backend.olderPoll.complete(_json([_recording('a', 'done')]));
    }
    for (final response in [backend.reload, backend.recovery]) {
      if (response != null && !response.isCompleted) {
        response.complete(_json(backend.freshRows(completed: true)));
      }
    }
    await _flush(tester);
    backend.client.close();
  }
}

// Ein älterer Listenabruf kann erst nach einem Upload fertig werden. Seine
// spätere Antwort darf weder die neue Aufnahme noch deren Analysebeobachtung verdrängen.
void main() {
  testWidgets(
    'alter Poll verdrängt weder neuen Upload noch dessen Beobachtung',
    (tester) async {
      final backend = _Backend();
      await _withOverlappingLoads(tester, backend, () async {
        expect(find.text('b.wav'), findsOneWidget);
        backend.olderPoll.complete(_json([_recording('a', 'done')]));
        await _settle(tester);
        expect(find.text('b.wav'), findsOneWidget);
        expect(find.text('Eingereiht'), findsOneWidget);

        await _advance(tester, 2);
        await _settle(tester);
        expect(
          backend.gets,
          4,
          reason: 'Der neue Versuch muss weiter beobachtet werden.',
        );
        expect(find.text('b.wav'), findsOneWidget);
        expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
        await _advance(tester, 6);
        expect(backend.gets, 4);
        expect(backend.analysisPosts, 0);
      });
    },
  );

  testWidgets(
    'alte Antwort übernimmt keinen inzwischen abgeschlossenen fremden Auftrag',
    (tester) async {
      final backend = _Backend(includeC: true);
      await _withOverlappingLoads(tester, backend, () async {
        // C ist im neueren Serverstand fehlgeschlagen. Die alte Antwort darf
        // weder die Zeile überschreiben noch nachträglich C als laufend merken.
        expect(_button('c', 'Analyse wiederholen'), findsOneWidget);
        backend.olderPoll.complete(
          _json([_recording('a', 'done'), _recording('c', 'queued')]),
        );
        await _settle(tester);
        expect(_button('c', 'Analyse wiederholen'), findsOneWidget);
        await tester.ensureVisible(_button('c', 'Analyse wiederholen'));
        await _settle(tester);
        await tester.tap(_button('c', 'Analyse wiederholen'));
        await _settle(tester);
        expect(
          backend.analysisPosts,
          1,
          reason:
              'Ein veralteter Listenstand darf keine lokale Startsperre erzeugen.',
        );
        expect(backend.lastAnalysisPath, '/recordings/c/analyze');
        expect(find.text('b.wav'), findsOneWidget);
      });
    },
  );

  testWidgets('veralteter Polltimeout zeigt über neueren Daten keine Warnung', (
    tester,
  ) async {
    final recovery = Completer<http.Response>();
    final backend = _Backend(recovery: recovery);
    await _withOverlappingLoads(tester, backend, () async {
      expect(find.text('b.wav'), findsOneWidget);
      await _advance(tester, 10);
      expect(
        find.textContaining(
          'Analysestatus konnte wegen einer Zeitüberschreitung',
        ),
        findsNothing,
      );
      expect(find.text('b.wav'), findsOneWidget);
      await _advance(tester, 2);
      expect(backend.gets, 4);
      recovery.complete(_json(backend.freshRows(completed: true)));
      await _settle(tester);
      expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
      await _advance(tester, 6);
      expect(backend.gets, 4);
      expect(backend.analysisPosts, 0);
    });
  });

  testWidgets('neuer Ladefehler wird nicht durch alten Pollerfolg ersetzt', (
    tester,
  ) async {
    final reload = Completer<http.Response>();
    final backend = _Backend(reload: reload);
    await _withOverlappingLoads(tester, backend, () async {
      reload.complete(_json({}, 503));
      await _settle(tester);
      expect(find.text('a.wav'), findsOneWidget);
      expect(find.text('Eingereiht'), findsOneWidget);
      expect(find.text('b.wav'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(_refreshError), findsOneWidget);
      expect(
        find.widgetWithText(SnackBarAction, 'Erneut versuchen'),
        findsOneWidget,
      );

      backend.olderPoll.complete(_json([_recording('a', 'done')]));
      await _settle(tester);
      // Der alte Erfolg darf weder den Bestand noch den aktuellen Fehler ändern.
      expect(find.text('a.wav'), findsOneWidget);
      expect(find.text('Eingereiht'), findsOneWidget);
      expect(_button('a', 'Ergebnisse anzeigen'), findsNothing);
      expect(find.text('b.wav'), findsNothing);
      expect(find.text(_refreshError), findsOneWidget);
      expect(
        find.widgetWithText(SnackBarAction, 'Erneut versuchen'),
        findsOneWidget,
      );

      await _advance(tester, 2);
      await _settle(tester);
      expect(backend.gets, 4);
      expect(find.text('b.wav'), findsOneWidget);
      expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
      // Die Snackbar verschwindet nach ihrer normalen Anzeigedauer.
      await _advance(tester, 6);
      await _settle(tester);
      expect(find.text(_refreshError), findsNothing);
      expect(
        find.widgetWithText(SnackBarAction, 'Erneut versuchen'),
        findsNothing,
      );
      expect(backend.gets, 4);
      expect(backend.analysisPosts, 0);
    }, settleReload: false);
  });

  testWidgets('alter Poll beendet keinen noch laufenden neueren Listenabruf', (
    tester,
  ) async {
    final reload = Completer<http.Response>();
    final backend = _Backend(reload: reload);
    await _withOverlappingLoads(tester, backend, () async {
      expect(find.text('a.wav'), findsOneWidget);
      expect(find.text('Eingereiht'), findsOneWidget);
      expect(find.text('b.wav'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      backend.olderPoll.complete(_json([_recording('a', 'done')]));
      await _flush(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('a.wav'), findsOneWidget);
      expect(find.text('Eingereiht'), findsOneWidget);
      expect(_button('a', 'Ergebnisse anzeigen'), findsNothing);
      expect(find.text('b.wav'), findsNothing);

      reload.complete(_json(backend.freshRows()));
      await _settle(tester);
      expect(find.text('b.wav'), findsOneWidget);
      expect(_button('a', 'Ergebnisse anzeigen'), findsOneWidget);
      expect(_button('b', 'Ergebnisse anzeigen'), findsNothing);
      await _advance(tester, 2);
      await _settle(tester);
      expect(backend.gets, 4);
      expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
      await _advance(tester, 6);
      expect(backend.gets, 4);
      expect(backend.analysisPosts, 0);
    }, settleReload: false);
  });

  testWidgets('alter HTTP-Fehler unterbricht die neuere Beobachtung nicht', (
    tester,
  ) async {
    final backend = _Backend();
    await _withOverlappingLoads(tester, backend, () async {
      backend.olderPoll.complete(_json({}, 500));
      await _settle(tester);
      expect(find.text('b.wav'), findsOneWidget);
      expect(
        find.text('Aufnahmen konnten nicht geladen werden.'),
        findsNothing,
      );
      await _advance(tester, 2);
      await _settle(tester);
      expect(backend.gets, 4);
      expect(find.text('Ergebnisse anzeigen'), findsNWidgets(2));
      await _advance(tester, 6);
      expect(backend.gets, 4);
      expect(backend.analysisPosts, 0);
    });
  });
}
