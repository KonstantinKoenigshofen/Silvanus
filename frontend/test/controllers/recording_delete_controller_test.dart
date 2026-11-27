// Prüft Löschberechtigung, Bestätigung und Konflikte mit gleichzeitigen
// Analyseaktionen.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/recordings_controller.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/recordings_api.dart';

const _activeMessage =
    'Die Aufnahme hat einen laufenden oder wartenden Analyseauftrag '
    'und kann gerade nicht gelöscht werden.';
const _confirmationError =
    'Die Löschbestätigung konnte nicht abgeschlossen werden.';
const _unconfirmedError =
    'Der Löschvorgang konnte nicht bestätigt werden. '
    'Die Liste wird aktualisiert.';

// Erzeugt eine Beispielzeile für die Aufnahmenliste, deren Status der Test vorgibt.
Recording _row(
  String id, {
  String status = 'uploaded',
  String? current,
  String? filename,
}) => Recording.fromJson({
  'id': id,
  'filename': filename ?? '$id.wav',
  'status': status,
  'current_analysis_attempt_id': current,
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

/// Verbindet die angeforderte Aufnahme mit der noch ausstehenden
/// Löschbestätigung.
class _DeleteCall {
  final String id;
  final response = Completer<void>();

  // Verbindet die gewünschte Aufnahme mit der ausstehenden Löschbestätigung der Test-API.
  _DeleteCall(this.id);
}

/// Simuliert Bestandsabrufe und steuerbare Löschaufrufe für den Controller.
class _RecordingsApi extends RecordingsApi {
  final gets = <Completer<List<Recording>>>[];
  final deletes = <_DeleteCall>[];
  Object? synchronousDeleteError;
  void Function()? onDelete;

  // Verbindet die simulierte Aufnahmeverwaltung mit dem beobachtbaren Testclient.
  _RecordingsApi(_Client client) : super(client: client);

  // Stellt einen steuerbaren Listenabruf bereit, den der Test mit einem Datenstand abschließt.
  @override
  Future<List<Recording>> getRecordings() {
    final response = Completer<List<Recording>>();
    gets.add(response);
    return response.future;
  }

  // Erfasst die Löschanforderung und lässt den Test ihren Abschluss steuern.
  @override
  Future<void> deleteRecording(String id) {
    final call = _DeleteCall(id);
    deletes.add(call);
    onDelete?.call();
    final error = synchronousDeleteError;
    if (error != null) throw error;
    return call.response.future;
  }
}

/// Simuliert einen offenen Analysestart für Überschneidungen mit einer
/// Löschaktion.
class _AnalysisApi extends AnalysisApi {
  final starts = <Completer<String?>>[];

  // Konfiguriert die simulierte Analyse-API mit dem HTTP-Client des Tests.
  _AnalysisApi(_Client client)
    : super(client: client, baseUrl: Uri.parse('http://127.0.0.1:8000'));

  // Simuliert einen Analysestart, um seine Wechselwirkung mit einem Löschvorgang zu prüfen.
  @override
  Future<String?> startAnalysis(String id, {bool reanalyze = false}) {
    final response = Completer<String?>();
    starts.add(response);
    return response.future;
  }
}

/// Stellt den Controller mit steuerbarem Bestand, Löschung und Analysestart
/// bereit.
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
    final before = api.gets.length;
    final future = controller.load();
    expect(api.gets, hasLength(before + 1));
    api.gets.last.complete(rows);
    final result = await future;
    await _flush(tester);
    return result;
  }
}

// Liefert den offenen Löschaufruf, damit der Test ihn bestätigen oder scheitern lassen kann.
_DeleteCall _openDelete(_Harness h) {
  expect(
    h.api.deletes,
    isNotEmpty,
    reason: 'Ein DELETE muss gestartet worden sein.',
  );
  final call = h.api.deletes.last;
  expect(
    call.response.isCompleted,
    isFalse,
    reason: 'Der erwartete DELETE muss noch offen sein.',
  );
  return call;
}

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

// Führt den Prüfabschnitt mit einem frischen Controller aus und räumt die Testressourcen danach
// auf.
Future<void> _withController(
  WidgetTester tester,
  Future<void> Function(_Harness harness) check,
) async {
  final h = _Harness();
  try {
    await check(h);
  } finally {
    h.disposeController();
    for (final response in h.api.gets) {
      if (!response.isCompleted) response.complete([]);
    }
    for (final call in h.api.deletes) {
      if (!call.response.isCompleted) call.response.complete();
    }
    for (final response in h.analysisApi.starts) {
      if (!response.isCompleted) response.complete(null);
    }
    await _flush(tester);
    h.client.close();
  }
}

// Vergleicht Löschmeldung und Nachladeentscheidung mit dem erwarteten Ergebnis.
void _expectOutcome(
  RecordingDeleteOutcome? outcome, {
  required String message,
  required bool shouldReload,
}) {
  expect(outcome, isNotNull);
  expect(outcome!.message, message);
  expect(outcome.shouldReload, shouldReload);
}

// Zwischen Löschfrage und Bestätigung kann ein neuer Serverstand eintreffen.
// Deshalb prüfen die Tests auch, ob ein inzwischen aktiver Auftrag das Löschen sperrt.
void main() {
  testWidgets(
    'Zulaessigkeit verlangt bekannten inaktiven Status ohne aktuelle Kennung',
    (tester) async {
      await _withController(tester, (h) async {
        for (final status in ['uploaded', 'done', 'failed']) {
          expect(
            h.controller.canDeleteRecording(_row('a', status: status)),
            isTrue,
          );
          expect(
            h.controller.canDeleteRecording(
              _row('a', status: status, current: 'attempt-a'),
            ),
            isFalse,
          );
        }
        for (final status in ['queued', 'processing', 'unknown']) {
          expect(
            h.controller.canDeleteRecording(_row('a', status: status)),
            isFalse,
          );
        }
        expect(h.api.gets, isEmpty);
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'lokaler Start, Pending, bestaetigte Loeschung und Dispose sperren Loeschen',
    (tester) async {
      await _withController(tester, (h) async {
        final c = h.controller;
        final start = c.startAnalysis('a');
        expect(c.isStartingAnalysis('a'), isTrue);
        c.observeAnalysis('b', analysisAttemptId: 'b1');
        c.markDeleted('c');
        expect(c.canDeleteRecording(_row('a')), isFalse);
        expect(c.canDeleteRecording(_row('b')), isFalse);
        expect(c.canDeleteRecording(_row('c')), isFalse);
        expect(c.canDeleteRecording(_row('d')), isTrue);
        h.disposeController();
        expect(c.canDeleteRecording(_row('d')), isFalse);
        h.analysisApi.starts.single.complete(null);
        expect(await start, isNull);
      });
    },
  );

  testWidgets(
    'neuester Controllerstand entscheidet und wird an confirm uebergeben',
    (tester) async {
      await _withController(tester, (h) async {
        final old = _row('a', status: 'queued', filename: 'alt.wav');
        final latest = _row('a', status: 'done', filename: 'aktuell.wav');
        await h.load(tester, [latest]);
        expect(h.controller.canDeleteRecording(old), isTrue);
        Recording? shown;
        final future = h.controller.deleteRecording(
          old,
          confirm: (recording) async {
            shown = recording;
            return true;
          },
        );
        await _flush(tester);
        expect(shown, same(latest));
        expect(shown!.filename, 'aktuell.wav');
        _openDelete(h).response.complete();
        _expectOutcome(
          await future,
          message: 'Aufnahme gelöscht.',
          shouldReload: true,
        );
      });
    },
  );

  testWidgets(
    'Sperre beginnt vor confirm und blockiert Doppelaufruf sowie Analysestart',
    (tester) async {
      await _withController(tester, (h) async {
        final c = h.controller;
        final confirmation = Completer<bool?>();
        var confirmations = 0;
        var busyDuringConfirm = false;
        final first = c.deleteRecording(
          _row('a'),
          confirm: (_) {
            confirmations++;
            busyDuringConfirm = c.isDeleting('a');
            return confirmation.future;
          },
        );
        expect(busyDuringConfirm, isTrue);
        expect(c.isDeleting('a'), isTrue);
        expect(c.canDeleteRecording(_row('a')), isFalse);
        expect(
          await c.deleteRecording(
            _row('a'),
            confirm: (_) async {
              confirmations++;
              return true;
            },
          ),
          isNull,
        );
        expect(await c.startAnalysis('a'), isNull);
        expect(confirmations, 1);
        expect(h.analysisApi.starts, isEmpty);
        expect(h.api.deletes, isEmpty);
        confirmation.complete(false);
        expect(await first, isNull);
        expect(c.isDeleting('a'), isFalse);
      });
    },
  );

  testWidgets(
    'verschiedene IDs loeschen unabhaengig und geben nur ihre eigene Sperre frei',
    (tester) async {
      await _withController(tester, (h) async {
        final a = Completer<bool?>();
        final b = Completer<bool?>();
        final first = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => a.future,
        );
        final second = h.controller.deleteRecording(
          _row('b'),
          confirm: (_) => b.future,
        );
        expect(h.controller.isDeleting('a'), isTrue);
        expect(h.controller.isDeleting('b'), isTrue);
        a.complete(true);
        b.complete(true);
        await _flush(tester);
        expect(h.api.deletes.map((call) => call.id), ['a', 'b']);
        h.api.deletes[0].response.complete();
        await _flush(tester);
        expect(await first, isNotNull);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.controller.isDeleting('b'), isTrue);
        h.api.deletes[1].response.complete();
        await second;
        expect(h.controller.isDeleting('b'), isFalse);
      });
    },
  );

  testWidgets(
    'false und null brechen ohne DELETE oder Entwertung der Liste ab',
    (tester) async {
      await _withController(tester, (h) async {
        final accepted = (await h.load(tester, [_row('a')]))!;
        for (final answer in <bool?>[false, null]) {
          final result = await h.controller.deleteRecording(
            _row('a'),
            confirm: (_) async => answer,
          );
          expect(result, isNull);
          expect(h.controller.isDeleting('a'), isFalse);
          expect(h.controller.canDeleteRecording(_row('a')), isTrue);
          expect(h.controller.isCurrent(accepted), isTrue);
          expect(h.controller.isDeleted('a'), isFalse);
        }
        expect(h.api.deletes, isEmpty);
        expect(h.api.gets, hasLength(1));
      });
    },
  );

  testWidgets('nach confirm entdeckter Serverauftrag verhindert DELETE', (
    tester,
  ) async {
    await _withController(tester, (h) async {
      final confirmation = Completer<bool?>();
      await h.load(tester, [_row('a')]);
      final future = h.controller.deleteRecording(
        _row('a'),
        confirm: (_) => confirmation.future,
      );
      await h.load(tester, [_row('a', status: 'queued', current: 'a1')]);
      confirmation.complete(true);
      _expectOutcome(
        await future,
        message: _activeMessage,
        shouldReload: false,
      );
      expect(h.api.deletes, isEmpty);
      expect(h.controller.isDeleting('a'), isFalse);
      expect(h.controller.isAnalysisPending('a'), isTrue);
    });
  });

  testWidgets(
    'lokal neu registriertes Pending waehrend confirm verhindert DELETE',
    (tester) async {
      await _withController(tester, (h) async {
        final confirmation = Completer<bool?>();
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        h.controller.observeAnalysis('a', analysisAttemptId: 'a1');
        confirmation.complete(true);
        _expectOutcome(
          await future,
          message: _activeMessage,
          shouldReload: false,
        );
        expect(h.api.deletes, isEmpty);
        expect(h.controller.isDeleting('a'), isFalse);
      });
    },
  );

  testWidgets(
    'neuer raw-currentAttempt sperrt auch bei weiterhin abgeschlossenem Status',
    (tester) async {
      await _withController(tester, (h) async {
        final confirmation = Completer<bool?>();
        await h.load(tester, [_row('a', status: 'done')]);
        final future = h.controller.deleteRecording(
          _row('a', status: 'done'),
          confirm: (_) => confirmation.future,
        );
        await h.load(tester, [_row('a', status: 'done', current: 'a1')]);
        confirmation.complete(true);
        _expectOutcome(
          await future,
          message: _activeMessage,
          shouldReload: false,
        );
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'erlaubter neuer Stand nach confirm wird nicht durch eigene Loeschsperre blockiert',
    (tester) async {
      await _withController(tester, (h) async {
        final confirmation = Completer<bool?>();
        await h.load(tester, [_row('a')]);
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        await h.load(tester, [
          _row('a', status: 'failed', filename: 'neu.wav'),
        ]);
        confirmation.complete(true);
        await _flush(tester);
        expect(h.controller.isDeleting('a'), isTrue);
        _openDelete(h).response.complete();
        _expectOutcome(
          await future,
          message: 'Aufnahme gelöscht.',
          shouldReload: true,
        );
        expect(h.controller.isDeleting('a'), isFalse);
      });
    },
  );

  testWidgets(
    'synchroner Dialogfehler bleibt vor API ohne Reload und Listenentwertung',
    (tester) async {
      await _withController(tester, (h) async {
        final accepted = (await h.load(tester, [_row('a')]))!;
        final result = await h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => throw StateError('Dialogfehler'),
        );
        _expectOutcome(
          result,
          message: _confirmationError,
          shouldReload: false,
        );
        expect(h.controller.isCurrent(accepted), isTrue);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.api.deletes, isEmpty);
        expect(h.api.gets, hasLength(1));
      });
    },
  );

  testWidgets(
    'Dialog-Timeout wird nicht als unklarer Server-Loeschvorgang behandelt',
    (tester) async {
      await _withController(tester, (h) async {
        final accepted = (await h.load(tester, [_row('a')]))!;
        final result = await h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async =>
              throw const ApiTimeoutException('Dialog zu langsam'),
        );
        _expectOutcome(
          result,
          message: _confirmationError,
          shouldReload: false,
        );
        expect(h.controller.isCurrent(accepted), isTrue);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'bestaetigter Erfolg entfernt nur Aufnahme und liefert Reloadauftrag ohne GET',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a'), _row('b')]);
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        expect(_openDelete(h).id, 'a');
        _openDelete(h).response.complete();
        _expectOutcome(
          await future,
          message: 'Aufnahme gelöscht.',
          shouldReload: true,
        );
        expect(h.controller.isDeleted('a'), isTrue);
        expect(h.controller.recordingById('a'), isNull);
        expect(h.controller.recordingById('b'), isNotNull);
        expect(h.controller.canDeleteRecording(_row('a')), isFalse);
        expect(h.api.gets, hasLength(1));
        expect(h.api.deletes, hasLength(1));
        await h.load(tester, [_row('a'), _row('b')]);
        expect(h.controller.recordingById('a'), isNull);
        expect(h.client.sends, 0);
      });
    },
  );

  testWidgets(
    'API-Timeout liefert Originalmeldung und Reload ohne automatischen zweiten DELETE',
    (tester) async {
      await _withController(tester, (h) async {
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        _openDelete(h).response.completeError(
          const ApiTimeoutException('Loeschantwort blieb aus'),
        );
        _expectOutcome(
          await future,
          message: 'Loeschantwort blieb aus',
          shouldReload: true,
        );
        expect(h.controller.isDeleted('a'), isFalse);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.api.deletes, hasLength(1));
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'API-Konflikt zeigt dessen Meldung und gibt die Loeschaktion wieder frei',
    (tester) async {
      await _withController(tester, (h) async {
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        _openDelete(h).response.completeError(
          const RecordingDeleteException(
            statusCode: 409,
            message: 'Dateizuordnung unklar',
          ),
        );
        _expectOutcome(
          await future,
          message: 'Dateizuordnung unklar',
          shouldReload: true,
        );
        expect(h.controller.isDeleted('a'), isFalse);
        expect(h.controller.canDeleteRecording(_row('a')), isTrue);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'allgemeiner API-Fehler meldet unbestaetigten Vorgang und verlangt Reload',
    (tester) async {
      await _withController(tester, (h) async {
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        _openDelete(
          h,
        ).response.completeError(StateError('Verbindung unterbrochen'));
        _expectOutcome(
          await future,
          message: _unconfirmedError,
          shouldReload: true,
        );
        expect(h.controller.isDeleted('a'), isFalse);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'synchroner API-Fehler gehoert nach Aufrufbeginn ebenfalls zur Serverphase',
    (tester) async {
      await _withController(tester, (h) async {
        final accepted = (await h.load(tester, [_row('a')]))!;
        h.api.synchronousDeleteError = StateError('direkter API-Fehler');
        final result = await h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        _expectOutcome(result, message: _unconfirmedError, shouldReload: true);
        expect(h.controller.isCurrent(accepted), isFalse);
        expect(h.controller.isDeleted('a'), isFalse);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.api.deletes, hasLength(1));
      });
    },
  );

  testWidgets(
    'Dialogbeginn erhaelt Listenquittung und erst API-Aufruf entwertet sie',
    (tester) async {
      await _withController(tester, (h) async {
        final accepted = (await h.load(tester, [_row('a')]))!;
        final confirmation = Completer<bool?>();
        bool? currentAtApiStart;
        h.api.onDelete = () =>
            currentAtApiStart = h.controller.isCurrent(accepted);
        final future = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        expect(h.controller.isCurrent(accepted), isTrue);
        expect(h.api.deletes, isEmpty);
        confirmation.complete(true);
        await _flush(tester);
        expect(currentAtApiStart, isFalse);
        _openDelete(h).response.complete();
        await future;
        expect(h.api.gets, hasLength(1));
      });
    },
  );

  testWidgets(
    'vor DELETE gestarteter GET kann nach API-Beginn keinen alten Stand uebernehmen',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a')]);
        final confirmation = Completer<bool?>();
        final deletion = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        final oldLoad = h.controller.load(background: true);
        expect(h.api.gets, hasLength(2));
        final oldResponse = h.api.gets.last;
        confirmation.complete(true);
        await _flush(tester);
        _openDelete(h);
        oldResponse.complete([_row('a'), _row('alt')]);
        expect(await oldLoad, isNull);
        expect(h.controller.recordingById('alt'), isNull);
        _openDelete(h).response.complete();
        await deletion;
        expect(h.controller.recordingById('a'), isNull);
        expect(h.api.gets, hasLength(2));
      });
    },
  );

  testWidgets(
    'nach Dispose starten weder confirm noch DELETE oder Benachrichtigung',
    (tester) async {
      await _withController(tester, (h) async {
        var confirms = 0;
        var notifications = 0;
        h.controller.addListener(() => notifications++);
        h.disposeController();
        final before = notifications;
        final result = await h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async {
            confirms++;
            return true;
          },
        );
        expect(result, isNull);
        expect(confirms, 0);
        expect(h.api.deletes, isEmpty);
        expect(notifications, before);
      });
    },
  );

  testWidgets(
    'Dispose waehrend confirm verhindert API trotz spaeter Zustimmung',
    (tester) async {
      await _withController(tester, (h) async {
        final confirmation = Completer<bool?>();
        var notifications = 0;
        h.controller.addListener(() => notifications++);
        final pending = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        expect(h.controller.isDeleting('a'), isTrue);
        h.disposeController();
        final before = notifications;
        confirmation.complete(true);
        expect(await pending, isNull);
        expect(h.api.deletes, isEmpty);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(h.controller.isDeleted('a'), isFalse);
        expect(notifications, before);
      });
    },
  );

  testWidgets(
    'Dispose verwirft spaeten DELETE-Erfolg ohne lokalen Tombstone oder Clientclose',
    (tester) async {
      await _withController(tester, (h) async {
        var notifications = 0;
        h.controller.addListener(() => notifications++);
        final pending = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        final response = _openDelete(h).response;
        h.disposeController();
        final before = notifications;
        response.complete();
        expect(await pending, isNull);
        expect(h.controller.isDeleted('a'), isFalse);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(notifications, before);
        expect(h.client.closes, 0);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'Dispose verwirft spaeten DELETE-Fehler ohne Meldung oder neuen GET',
    (tester) async {
      await _withController(tester, (h) async {
        var notifications = 0;
        h.controller.addListener(() => notifications++);
        final pending = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        final response = _openDelete(h).response;
        h.disposeController();
        final before = notifications;
        response.completeError(const ApiTimeoutException('spaeter Timeout'));
        expect(await pending, isNull);
        expect(h.controller.isDeleted('a'), isFalse);
        expect(h.controller.isDeleting('a'), isFalse);
        expect(notifications, before);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'nach abgewiesener Aufnahme wird confirm nicht aufgerufen und nichts entwertet',
    (tester) async {
      await _withController(tester, (h) async {
        final stale = _row('a');
        final accepted = (await h.load(tester, [
          _row('a', status: 'done', current: 'a1'),
        ]))!;
        var confirms = 0;
        var notifications = 0;
        h.controller.addListener(() => notifications++);
        final outcome = await h.controller.deleteRecording(
          stale,
          confirm: (_) async {
            confirms++;
            return true;
          },
        );
        expect(outcome, isNull);
        expect(confirms, 0);
        expect(notifications, 0);
        expect(h.controller.isCurrent(accepted), isTrue);
        expect(h.api.deletes, isEmpty);
      });
    },
  );
}
