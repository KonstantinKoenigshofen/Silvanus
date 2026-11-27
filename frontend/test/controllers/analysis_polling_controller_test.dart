// Prüft die Statusabfragen des Controllers und die Zuordnung zu aktiven
// Analyseversuchen.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/recordings_controller.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/recordings_api.dart';

const _timeoutWarning =
    'Analysestatus konnte wegen einer Zeitüberschreitung nicht '
    'aktualisiert werden. Die angezeigten Daten können veraltet sein. '
    'Neuer Versuch erfolgt automatisch.';

// Erzeugt eine Beispielzeile für die Aufnahmenliste, deren Status der Test vorgibt.
Recording _row(
  String id,
  String status, {
  String? current,
  String? completed,
}) => Recording.fromJson({
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'current_analysis_attempt_id': current,
  'last_completed_analysis_attempt_id': completed,
});

/// Erkennt unerwartete Netzwerkaufrufe und beobachtet, wann der Testclient
/// geschlossen wird.
class _Client extends http.BaseClient {
  int sends = 0;
  int closes = 0;

  // Meldet einen unerwarteten HTTP-Aufruf, damit der Test keine echte Netzwerkverbindung
  // verwendet.
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    return Future.error(StateError('Unerwarteter HTTP-Aufruf'));
  }

  // Zählt das Schließen des Clients, damit der Test seine Lebensdauer überprüfen kann.
  @override
  void close() {
    closes++;
    super.close();
  }
}

/// Liefert steuerbare Upload- und Listenantworten für die Statusbeobachtung.
class _RecordingsApi extends RecordingsApi {
  final gets = <Completer<List<Recording>>>[];
  final uploads = <Completer<RecordingUploadResult>>[];

  // Verbindet die simulierte Aufnahmeverwaltung mit dem beobachtbaren Testclient.
  _RecordingsApi(_Client client) : super(client: client);

  // Stellt einen steuerbaren Listenabruf bereit, den der Test mit einem Datenstand abschließt.
  @override
  Future<List<Recording>> getRecordings() {
    final response = Completer<List<Recording>>();
    gets.add(response);
    return response.future;
  }

  // Hält eine simulierte Uploadantwort offen, damit der Test den Analysestart beim Upload
  // bestätigen kann.
  @override
  Future<RecordingUploadResult> uploadRecording({
    required String filename,
    required List<int> bytes,
  }) {
    final response = Completer<RecordingUploadResult>();
    uploads.add(response);
    return response.future;
  }
}

/// Hält Startbestätigungen mit Versuchskennung bis zur Freigabe durch den Test
/// offen.
class _AnalysisApi extends AnalysisApi {
  final starts = <Completer<String?>>[];

  // Konfiguriert die simulierte Analyse-API mit dem HTTP-Client des Tests.
  _AnalysisApi(_Client client)
    : super(client: client, baseUrl: Uri.parse('http://127.0.0.1:8000'));

  // Merkt sich die offene Startanfrage und überlässt die Rückgabe der Versuchs-ID dem Test.
  @override
  Future<String?> startAnalysis(String id, {bool reanalyze = false}) {
    final response = Completer<String?>();
    starts.add(response);
    return response.future;
  }
}

/// Verbindet den Controller mit steuerbaren Abrufen für die geplanten
/// Polling-Zeitpunkte.
class _Harness {
  final client = _Client();
  late final api = _RecordingsApi(client);
  late final analysisApi = _AnalysisApi(client);
  late final controller = RecordingsController(
    api: api,
    analysisApi: analysisApi,
  );
  bool _disposed = false;

  // Gibt den Controller genau einmal frei, auch wenn der Test ihn bereits geschlossen hat.
  void disposeController() {
    if (_disposed) return;
    _disposed = true;
    controller.dispose();
  }

  // Löst einen Listenabruf aus und beantwortet ihn mit den vorgegebenen Aufnahmen.
  Future<RecordingsLoadResult?> load(
    WidgetTester tester,
    List<Recording> rows,
  ) async {
    final pending = controller.load();
    _openGet(this).complete(rows);
    final result = await pending;
    await _flush(tester);
    return result;
  }

  // Löst über die Testuhr einen Statusabruf aus und beantwortet ihn mit den angegebenen
  // Aufnahmen.
  Future<void> poll(WidgetTester tester, List<Recording> rows) async {
    final before = api.gets.length;
    await _advance(tester, 2);
    expect(api.gets, hasLength(before + 1));
    _openGet(this).complete(rows);
    await _flush(tester);
  }
}

// Findet den noch unbeantworteten Listenabruf, den der Test als Nächstes abschließen soll.
Completer<List<Recording>> _openGet(_Harness harness) {
  expect(
    harness.api.gets,
    isNotEmpty,
    reason: 'Ein neuer Listenabruf muss gestartet worden sein.',
  );
  final response = harness.api.gets.last;
  expect(
    response.isCompleted,
    isFalse,
    reason:
        'Hier wird ein offener GET erwartet. Der bereits abgeschlossene '
        'vorherige Abruf darf nicht erneut beantwortet werden.',
  );
  return response;
}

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

// Führt den Prüfabschnitt mit einem frischen Controller aus und räumt die Testressourcen danach
// auf.
Future<void> _withController(
  WidgetTester tester,
  Future<void> Function(_Harness harness) check,
) async {
  final harness = _Harness();
  try {
    await check(harness);
  } finally {
    harness.disposeController();
    for (final response in harness.api.gets) {
      if (!response.isCompleted) response.complete([]);
    }
    for (final response in harness.analysisApi.starts) {
      if (!response.isCompleted) response.complete(null);
    }
    for (final response in harness.api.uploads) {
      if (!response.isCompleted) {
        response.complete(
          RecordingUploadResult.fromJson({
            'id': 'cleanup',
            'status': 'uploaded',
            'analysis_status': 'not_queued',
          }),
        );
      }
    }
    await _flush(tester);
    harness.client.close();
  }
}

// Sobald ein Analyseversuch beobachtet wird, fragt der Controller die Liste per Timer ab.
// Die Tests lassen die Zeit gezielt vorrücken und liefern passende Statuswechsel.
void main() {
  for (final localStart in [false, true]) {
    for (final terminal in ['done', 'failed']) {
      testWidgets(
        'uebersprungener Folgeversuch $terminal gibt Sperre frei (lokal: $localStart)',
        (tester) async {
          await _withController(tester, (h) async {
            if (localStart) {
              await h.load(tester, [_row('a', 'uploaded')]);
              final start = h.controller.startAnalysis('a');
              h.analysisApi.starts.single.complete('erster');
              await start;
            } else {
              await h.load(tester, [_row('a', 'queued', current: 'erster')]);
            }
            // Ein anderer Client hat inzwischen einen weiteren Versuch beendet.
            await h.poll(tester, [_row('a', terminal, completed: 'folge')]);
            expect(h.controller.isAnalysisPending('a'), isFalse);
            expect(
              h.controller.canDeleteRecording(h.controller.recordingById('a')!),
              isTrue,
            );
            await _advance(tester, 6);
            expect(h.api.gets, hasLength(2));
            expect(h.analysisApi.starts, hasLength(localStart ? 1 : 0));
          });
        },
      );
    }
  }

  for (final status in ['queued', 'processing']) {
    testWidgets('uebernimmt $status Folgeversuch bis zu dessen Abschluss', (
      tester,
    ) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'processing', current: 'erster')]);
        await h.poll(tester, [
          _row('a', status, current: 'folge', completed: 'erster'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        expect(await h.controller.startAnalysis('a', reanalyze: true), isNull);
        expect(
          h.controller.canDeleteRecording(h.controller.recordingById('a')!),
          isFalse,
        );
        await h.poll(tester, [_row('a', 'done', completed: 'folge')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        await _advance(tester, 6);
        expect(h.api.gets, hasLength(3));
        expect(h.analysisApi.starts, isEmpty);
      });
    });
  }

  testWidgets('Abschluss mit aktiver Kennung gibt die Sperre nicht frei', (
    tester,
  ) async {
    await _withController(tester, (h) async {
      await h.load(tester, [_row('a', 'queued', current: 'erster')]);
      await h.poll(tester, [
        _row('a', 'done', current: 'folge', completed: 'erster'),
      ]);
      expect(h.controller.isAnalysisPending('a'), isTrue);
      await h.poll(tester, [_row('a', 'done', completed: 'folge')]);
      expect(h.controller.isAnalysisPending('a'), isFalse);
    });
  });

  testWidgets(
    'angenommener Start wird vor Freigabe seiner HTTP-Sperre beobachtet',
    (tester) async {
      await _withController(tester, (h) async {
        final c = h.controller;
        await h.load(tester, [_row('a', 'uploaded')]);
        final states = <({bool starting, bool pending})>[];
        c.addListener(
          () => states.add((
            starting: c.isStartingAnalysis('a'),
            pending: c.isAnalysisPending('a'),
          )),
        );
        final start = c.startAnalysis('a');
        expect(c.isStartingAnalysis('a'), isTrue);
        h.analysisApi.starts.single.complete('attempt-a');
        await _flush(tester);
        expect(await start, isNotNull);
        expect(c.isStartingAnalysis('a'), isFalse);
        expect(c.isAnalysisPending('a'), isTrue);
        expect(states, isNot(contains((starting: false, pending: false))));
        expect(await c.startAnalysis('a'), isNull);
        expect(h.analysisApi.starts, hasLength(1));
        await h.poll(tester, [_row('a', 'done', completed: 'attempt-a')]);
        expect(c.isAnalysisPending('a'), isFalse);
        expect(h.client.sends, 0);
      });
    },
  );

  testWidgets(
    'queued Upload registriert seinen bestaetigten Versuch vor Freigabe',
    (tester) async {
      await _withController(tester, (h) async {
        final c = h.controller;
        await h.load(tester, []);
        final states = <({bool uploading, bool pending})>[];
        c.addListener(
          () => states.add((
            uploading: c.isUploading,
            pending: c.isAnalysisPending('b'),
          )),
        );
        final upload = c.upload(
          pickAudioFile: () async => (filename: 'b.wav', bytes: [1]),
        );
        await _flush(tester);
        h.api.uploads.single.complete(
          RecordingUploadResult.fromJson({
            'id': 'b',
            'status': 'uploaded',
            'analysis_status': 'queued',
            'analysis_attempt_id': 'attempt-b',
          }),
        );
        await _flush(tester);
        expect((await upload)!.shouldReload, isTrue);
        expect(c.isUploading, isFalse);
        expect(c.isAnalysisPending('b'), isTrue);
        expect(states, isNot(contains((uploading: false, pending: false))));
        expect(h.analysisApi.starts, isEmpty);
        await h.poll(tester, [_row('b', 'done', completed: 'attempt-b')]);
        expect(c.isAnalysisPending('b'), isFalse);
      });
    },
  );

  testWidgets(
    'Listenantwort uebernimmt queued und processing in einen gemeinsamen Timer',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [
          _row('a', 'queued', current: 'attempt-a'),
          _row('b', 'processing', current: 'attempt-b'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        expect(h.controller.isAnalysisPending('b'), isTrue);
        await h.poll(tester, [
          _row('a', 'done', completed: 'attempt-a'),
          _row('b', 'done', completed: 'attempt-b'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.controller.isAnalysisPending('b'), isFalse);
        await _advance(tester, 6);
        expect(h.api.gets, hasLength(2));
        expect(h.analysisApi.starts, isEmpty);
      });
    },
  );

  testWidgets(
    'Legacy-Erstanalyse endet bei done oder failed und stoppt danach',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'uploaded'), _row('b', 'uploaded')]);
        h.controller.observeAnalysis('a');
        h.controller.observeAnalysis('b');
        await h.poll(tester, [_row('a', 'done'), _row('b', 'failed')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.controller.isAnalysisPending('b'), isFalse);
        await _advance(tester, 6);
        expect(h.api.gets, hasLength(2));
      });
    },
  );

  testWidgets(
    'vor Bestaetigung gestarteter Poll darf den neuen Versuch nicht beenden',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'alt')]);
        await _advance(tester, 2);
        h.controller.observeAnalysis('a', analysisAttemptId: 'neu');
        _openGet(h).complete([_row('a', 'done', completed: 'alt')]);
        await _flush(tester);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [
          _row('a', 'processing', current: 'neu', completed: 'alt'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'neu')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        await _advance(tester, 4);
        expect(h.api.gets, hasLength(4));
      });
    },
  );

  testWidgets(
    'fehlgeschlagener passender Versuch beendet nur seine eigene Beobachtung',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [
          _row('a', 'queued', current: 'a1'),
          _row('b', 'queued', current: 'b1'),
        ]);
        await h.poll(tester, [
          _row('a', 'failed', completed: 'a1'),
          _row('b', 'queued', current: 'b1'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.controller.isAnalysisPending('b'), isTrue);
        await h.poll(tester, [
          _row('a', 'failed', completed: 'a1'),
          _row('b', 'done', completed: 'b1'),
        ]);
        expect(h.controller.isAnalysisPending('b'), isFalse);
      });
    },
  );

  testWidgets(
    'passende Abschlusskennung bei processing beendet die Beobachtung nicht',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await h.poll(tester, [
          _row('a', 'processing', current: 'a1', completed: 'a1'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );

  testWidgets(
    'Legacy-Reanalyse muss processing sehen bevor altes done gelten darf',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'done')]);
        h.controller.observeAnalysis('a', reanalyze: true);
        await h.poll(tester, [_row('a', 'done')]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'processing')]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );

  testWidgets(
    'vor Bestaetigung gestartete Vordergrundliste ersetzt keine neue Beobachtung',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'uploaded')]);
        final older = h.controller.load();
        h.controller.observeAnalysis('a', analysisAttemptId: 'neu');
        _openGet(h).complete([_row('a', 'queued', current: 'alt')]);
        await older;
        await _flush(tester);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'neu')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );

  testWidgets(
    'Vordergrundliste beendet Pending erst beim naechsten aktuellen Poll',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await h.load(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, []);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        await _advance(tester, 4);
        expect(h.api.gets, hasLength(3));
      });
    },
  );

  testWidgets(
    'offener Poll bleibt auch ueber mehrere Ticks der einzige Poll-GET',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [
          _row('a', 'queued', current: 'a1'),
          _row('b', 'queued', current: 'b1'),
        ]);
        h.controller.observeAnalysis('b', analysisAttemptId: 'b1');
        await _advance(tester, 2);
        expect(h.api.gets, hasLength(2));
        await _advance(tester, 6);
        expect(h.api.gets, hasLength(2));
        _openGet(h).complete([
          _row('a', 'processing', current: 'a1'),
          _row('b', 'processing', current: 'b1'),
        ]);
        await _flush(tester);
        await h.poll(tester, [
          _row('a', 'done', completed: 'a1'),
          _row('b', 'done', completed: 'b1'),
        ]);
        expect(h.api.gets, hasLength(3));
      });
    },
  );

  testWidgets(
    'Polls bei idle oder offenem Vordergrundladen werden ohne GET zurueckgestellt',
    (tester) async {
      await _withController(tester, (h) async {
        h.controller.observeAnalysis('a', analysisAttemptId: 'a1');
        await _advance(tester, 2);
        expect(h.api.gets, isEmpty);
        final foreground = h.controller.load();
        await _advance(tester, 4);
        expect(h.api.gets, hasLength(1));
        h.api.gets.single.complete([_row('a', 'queued', current: 'a1')]);
        final result = (await foreground)!;
        await _flush(tester);
        expect(h.controller.isCurrent(result), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );

  testWidgets(
    'alter Pollerfolg verdraengt weder neuere Daten noch neue Beobachtungen',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        final older = _openGet(h);
        await h.load(tester, [
          _row('a', 'queued', current: 'a1'),
          _row('b', 'queued', current: 'b1'),
        ]);
        older.complete([_row('a', 'done', completed: 'a1')]);
        await _flush(tester);
        expect(h.controller.recordingById('b'), isNotNull);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        expect(h.controller.isAnalysisPending('b'), isTrue);
        await h.poll(tester, [
          _row('a', 'done', completed: 'a1'),
          _row('b', 'done', completed: 'b1'),
        ]);
        expect(h.controller.isAnalysisPending('b'), isFalse);
      });
    },
  );

  testWidgets(
    'veralteter Polltimeout zeigt keine Warnung ueber neueren Daten',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        final older = _openGet(h);
        await h.load(tester, [
          _row('a', 'queued', current: 'a1'),
          _row('neu', 'uploaded'),
        ]);
        older.completeError(const ApiTimeoutException('alter Polltimeout'));
        await _flush(tester);
        expect(h.controller.pollingErrorMessage, isNull);
        expect(h.controller.recordingById('neu'), isNotNull);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
      });
    },
  );

  testWidgets(
    'neuer Vordergrundfehler bleibt trotz altem Pollerfolg bis aktueller Poll gelingt',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        final older = _openGet(h);
        final newer = h.controller.load();
        final error = StateError('neuer Listenfehler');
        _openGet(h).completeError(error);
        await newer;
        older.complete([_row('a', 'done', completed: 'a1')]);
        await _flush(tester);
        expect(h.controller.status, RecordingsLoadStatus.failed);
        expect(h.controller.error, same(error));
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.status, RecordingsLoadStatus.ready);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );

  testWidgets(
    'Polltimeout erhaelt Liste und Pending und wird beim naechsten Tick erneut versucht',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        _openGet(h).completeError(const ApiTimeoutException('Timeout'));
        await _flush(tester);
        expect(h.controller.status, RecordingsLoadStatus.ready);
        expect(h.controller.recordingById('a')!.status, RecordingStatus.queued);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        expect(h.controller.pollingErrorMessage, _timeoutWarning);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.pollingErrorMessage, isNull);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.analysisApi.starts, isEmpty);
        expect(h.client.sends, 0);
      });
    },
  );

  testWidgets(
    'gewoehnlicher Pollfehler erhaelt Daten und erlaubt spaetere Erholung',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        _openGet(h).completeError(StateError('voruebergehend offline'));
        await _flush(tester);
        expect(h.controller.status, RecordingsLoadStatus.ready);
        expect(h.controller.recordingById('a'), isNotNull);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        expect(h.controller.pollingErrorMessage, isNull);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.analysisApi.starts, isEmpty);
      });
    },
  );

  testWidgets(
    'waehrend offenem Poll neu hinzugefuegte Beobachtung ueberlebt dessen fehlenden Eintrag',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        h.controller.observeAnalysis('b', analysisAttemptId: 'b1');
        _openGet(h).complete([_row('a', 'done', completed: 'a1')]);
        await _flush(tester);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.controller.isAnalysisPending('b'), isTrue);
        await h.poll(tester, [_row('b', 'done', completed: 'b1')]);
        expect(h.controller.isAnalysisPending('b'), isFalse);
      });
    },
  );

  testWidgets(
    'waehrend offenem Poll erneuerte Beobachtung wird nicht durch alten Abschluss beendet',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'alt')]);
        await _advance(tester, 2);
        h.controller.observeAnalysis('a', analysisAttemptId: 'neu');
        _openGet(h).complete([_row('a', 'done', completed: 'alt')]);
        await _flush(tester);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'neu')]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );

  testWidgets(
    'Poll entdeckt fremden Auftrag bevor der letzte alte Auftrag den Timer stoppt',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await h.poll(tester, [
          _row('a', 'done', completed: 'a1'),
          _row('c', 'queued', current: 'c1'),
        ]);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.controller.isAnalysisPending('c'), isTrue);
        await h.poll(tester, [_row('c', 'done', completed: 'c1')]);
        expect(h.controller.isAnalysisPending('c'), isFalse);
        await _advance(tester, 4);
        expect(h.api.gets, hasLength(3));
      });
    },
  );

  testWidgets(
    'markDeleted entfernt letztes Pending und entwertet offenen Poll ohne Wiederkehr',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        h.controller.markDeleted('a');
        expect(h.controller.isAnalysisPending('a'), isFalse);
        _openGet(h).complete([_row('a', 'queued', current: 'a1')]);
        await _flush(tester);
        expect(h.controller.recordingById('a'), isNull);
        expect(h.controller.isDeleted('a'), isTrue);
        await _advance(tester, 6);
        expect(h.api.gets, hasLength(2));
      });
    },
  );

  testWidgets(
    'Dispose stoppt Timer und ignoriert offene Pollerfolge und Fehler ohne Clientclose',
    (tester) async {
      for (final fails in [false, true]) {
        await _withController(tester, (h) async {
          await h.load(tester, [_row('a', 'queued', current: 'a1')]);
          var notifications = 0;
          h.controller.addListener(() => notifications++);
          await _advance(tester, 2);
          h.disposeController();
          final before = notifications;
          if (fails) {
            _openGet(
              h,
            ).completeError(const ApiTimeoutException('nach Dispose'));
          } else {
            _openGet(h).complete([
              _row('a', 'done', completed: 'a1'),
              _row('neu', 'queued', current: 'n1'),
            ]);
          }
          await _flush(tester);
          await _advance(tester, 6);
          expect(notifications, before);
          expect(h.controller.pollingErrorMessage, isNull);
          expect(h.controller.recordingById('neu'), isNull);
          expect(h.api.gets, hasLength(2));
          expect(h.client.closes, 0);
        });
      }
    },
  );

  testWidgets(
    'Beobachtung geloeschter IDs oder nach Dispose bleibt ohne Timer und Benachrichtigung',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'uploaded')]);
        h.controller.markDeleted('a');
        var notifications = 0;
        h.controller.addListener(() => notifications++);
        h.controller.observeAnalysis('a', analysisAttemptId: 'a1');
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(notifications, 0);
        await _advance(tester, 4);
        expect(h.api.gets, hasLength(1));
        h.disposeController();
        h.controller.observeAnalysis('b', analysisAttemptId: 'b1');
        expect(h.controller.isAnalysisPending('b'), isFalse);
        await _advance(tester, 4);
        expect(h.api.gets, hasLength(1));
        expect(notifications, 0);
      });
    },
  );

  testWidgets(
    'veralteter Pollerfolg kann eine bestehende Timeoutwarnung nicht loeschen',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        await _advance(tester, 2);
        _openGet(h).completeError(const ApiTimeoutException('Timeout'));
        await _flush(tester);
        expect(h.controller.pollingErrorMessage, _timeoutWarning);
        await _advance(tester, 2);
        final older = _openGet(h);
        await h.load(tester, [_row('a', 'queued', current: 'a1')]);
        older.complete([_row('a', 'done', completed: 'a1')]);
        await _flush(tester);
        expect(h.controller.pollingErrorMessage, _timeoutWarning);
        expect(h.controller.isAnalysisPending('a'), isTrue);
        await h.poll(tester, [_row('a', 'done', completed: 'a1')]);
        expect(h.controller.pollingErrorMessage, isNull);
        expect(h.controller.isAnalysisPending('a'), isFalse);
      });
    },
  );
}
