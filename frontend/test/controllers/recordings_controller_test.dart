// Prüft Laden, Wiederholen und Übernehmen von Listenabrufen im
// Aufnahmen-Controller.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/recordings_controller.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/recordings_api.dart';

// Erstellt eine hochgeladene Beispielaufnahme mit der angegebenen ID.
Recording _recording(String id) =>
    Recording.fromJson({'id': id, 'filename': '$id.wav', 'status': 'uploaded'});

// Extrahiert die Aufnahme-IDs, um Inhalt und Reihenfolge einer Liste zu vergleichen.
List<String> _ids(Iterable<Recording> recordings) =>
    recordings.map((recording) => recording.id).toList();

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

/// Stellt Listenabrufe bereit, die der Test in frei wählbarer Reihenfolge
/// beantwortet.
class _Api extends RecordingsApi {
  final requests = <Completer<List<Recording>>>[];

  // Bindet die steuerbaren Listenabrufe an den HTTP-Client des Tests.
  _Api(_Client client) : super(client: client);

  // Erfasst den Listenabruf und lässt den Test dessen Ergebnis oder Fehler liefern.
  @override
  Future<List<Recording>> getRecordings() {
    final request = Completer<List<Recording>>();
    requests.add(request);
    return request.future;
  }
}

/// Stellt den Controller für erfolgreiche und fehlgeschlagene Listenabrufe
/// bereit.
class _Harness {
  final client = _Client();
  late final api = _Api(client);
  late final controller = RecordingsController(api: api);
  bool _disposed = false;

  // Gibt den Controller genau einmal frei, auch wenn der Test ihn bereits geschlossen hat.
  void disposeController() {
    if (_disposed) return;
    _disposed = true;
    controller.dispose();
  }

  // Räumt den Testcontroller auf und schließt den dazugehörigen HTTP-Client.
  void close() {
    disposeController();
    client.close();
  }

  // Startet einen Listenabruf und schließt ihn mit den gewünschten Testaufnahmen ab.
  Future<RecordingsLoadResult?> succeed(List<Recording> recordings) async {
    final future = controller.load();
    api.requests.last.complete(recordings);
    return future;
  }

  // Lässt den Listenabruf scheitern und gibt den ausgelösten Fehler für den Vergleich zurück.
  Future<Object> fail() async {
    final error = StateError('Backend nicht erreichbar');
    final future = controller.load();
    api.requests.last.completeError(error);
    await future;
    return error;
  }
}

// Listenabrufe können in anderer Reihenfolge ankommen, als sie gestartet wurden.
// Die Tests geben ältere Antworten gezielt erst nach dem neueren Abruf frei.
void main() {
  late _Harness harness;
  late RecordingsController controller;

  setUp(() {
    harness = _Harness();
    controller = harness.controller;
  });

  tearDown(() => harness.close());

  test('beginnt ohne Abruf und ohne vorgetaeuschte Aufnahmedaten', () {
    expect(controller.status, RecordingsLoadStatus.idle);
    expect(controller.recordings, isEmpty);
    expect(controller.error, isNull);
    expect(controller.recordingById('a'), isNull);
    expect(harness.api.requests, isEmpty);
  });

  test('meldet Laden synchron und uebernimmt die erfolgreiche Liste', () async {
    final states = <RecordingsLoadStatus>[];
    controller.addListener(() => states.add(controller.status));

    final future = controller.load();
    expect(controller.status, RecordingsLoadStatus.loading);
    expect(states.last, RecordingsLoadStatus.loading);
    expect(harness.api.requests, hasLength(1));

    final recording = _recording('a');
    harness.api.requests.single.complete([recording]);
    final result = (await future)!;
    expect(controller.status, RecordingsLoadStatus.ready);
    expect(states.last, RecordingsLoadStatus.ready);
    expect(controller.recordingById('a'), same(recording));
    expect(_ids(controller.recordings), ['a']);
    expect(result.error, isNull);
    expect(_ids(result.recordings!), ['a']);
    expect(controller.isCurrent(result), isTrue);
  });

  test('eine leere erfolgreiche Liste ist bereit und kein Fehler', () async {
    await harness.succeed([]);
    expect(controller.status, RecordingsLoadStatus.ready);
    expect(controller.recordings, isEmpty);
    expect(controller.error, isNull);
  });

  test(
    'liefert Ladefehler als Zustand und startet keinen weiteren GET',
    () async {
      final error = StateError('offline');
      final future = controller.load();
      harness.api.requests.single.completeError(error);

      final result = (await future)!;
      expect(controller.status, RecordingsLoadStatus.failed);
      expect(controller.error, same(error));
      expect(result.error, same(error));
      expect(result.recordings, isNull);
      expect(controller.isCurrent(result), isTrue);
      await Future<void>.value();
      expect(harness.api.requests, hasLength(1));
      expect(harness.client.sends, 0);
    },
  );

  test(
    'manueller Retry entfernt den Fehler und kann erfolgreich laden',
    () async {
      await harness.fail();
      final retry = controller.retry();
      expect(controller.status, RecordingsLoadStatus.loading);
      expect(controller.error, isNull);
      expect(harness.api.requests, hasLength(2));

      harness.api.requests.last.complete([_recording('retry')]);
      final result = (await retry)!;
      expect(controller.status, RecordingsLoadStatus.ready);
      expect(_ids(controller.recordings), ['retry']);
      expect(controller.isCurrent(result), isTrue);
    },
  );

  test(
    'Retry sperrt Doppelklicks und startet nur aus einem Fehlerzustand',
    () async {
      expect(await controller.retry(), isNull);
      expect(harness.api.requests, isEmpty);
      await harness.fail();

      final first = controller.retry();
      final second = controller.retry();
      expect(harness.api.requests, hasLength(2));
      expect(await second, isNull);
      harness.api.requests.last.complete([]);
      await first;
      expect(await controller.retry(), isNull);
      expect(harness.api.requests, hasLength(2));
    },
  );

  test('ein neuer Erfolg behaelt Vorrang vor einem aelteren Erfolg', () async {
    final older = controller.load();
    final newer = controller.load();
    harness.api.requests[1].complete([_recording('neu')]);
    final currentResult = (await newer)!;
    harness.api.requests[0].complete([_recording('alt')]);

    expect(await older, isNull);
    expect(_ids(controller.recordings), ['neu']);
    expect(controller.recordingById('alt'), isNull);
    expect(controller.isCurrent(currentResult), isTrue);
  });

  test('ein alter Fehler verdraengt keinen neueren Erfolg', () async {
    final older = controller.load();
    final newer = controller.load();
    harness.api.requests[1].complete([_recording('neu')]);
    await newer;
    harness.api.requests[0].completeError(StateError('alter Fehler'));

    expect(await older, isNull);
    expect(controller.status, RecordingsLoadStatus.ready);
    expect(controller.error, isNull);
    expect(_ids(controller.recordings), ['neu']);
  });

  test('ein alter Fehler beendet keinen noch offenen neueren Abruf', () async {
    final older = controller.load();
    final newer = controller.load();
    harness.api.requests[0].completeError(StateError('alter Fehler'));

    expect(await older, isNull);
    expect(controller.status, RecordingsLoadStatus.loading);
    expect(controller.error, isNull);
    harness.api.requests[1].complete([_recording('neu')]);
    await newer;
    expect(_ids(controller.recordings), ['neu']);
  });

  test('ein alter Erfolg ersetzt keinen neueren Ladefehler', () async {
    final older = controller.load();
    final newer = controller.load();
    final error = StateError('neuer Fehler');
    harness.api.requests[1].completeError(error);
    await newer;
    harness.api.requests[0].complete([_recording('alt')]);

    expect(await older, isNull);
    expect(controller.status, RecordingsLoadStatus.failed);
    expect(controller.error, same(error));
    expect(controller.recordings, isEmpty);
  });

  test(
    'Hintergrundabruf laesst Daten sichtbar und aktualisiert bei Erfolg',
    () async {
      await harness.succeed([_recording('a')]);
      final background = controller.load(background: true);
      expect(controller.status, RecordingsLoadStatus.ready);
      expect(_ids(controller.recordings), ['a']);

      harness.api.requests.last.complete([_recording('b')]);
      final result = (await background)!;
      expect(controller.status, RecordingsLoadStatus.ready);
      expect(_ids(controller.recordings), ['b']);
      expect(controller.recordingById('a'), isNull);
      expect(controller.isCurrent(result), isTrue);
    },
  );

  test(
    'Hintergrundfehler erhaelt Liste und wird dem Aufrufer zurueckgegeben',
    () async {
      await harness.succeed([_recording('a')]);
      final background = controller.load(background: true);
      final error = StateError('Poll fehlgeschlagen');
      harness.api.requests.last.completeError(error);

      final result = (await background)!;
      expect(result.error, same(error));
      expect(result.recordings, isNull);
      expect(controller.isCurrent(result), isTrue);
      expect(controller.status, RecordingsLoadStatus.ready);
      expect(controller.error, isNull);
      expect(_ids(controller.recordings), ['a']);
      expect(harness.api.requests, hasLength(2));
    },
  );

  test(
    'Poll wird ohne GET zurueckgestellt solange Vordergrundladen offen ist',
    () async {
      expect(await controller.load(background: true), isNull);
      expect(harness.api.requests, isEmpty);

      final foreground = controller.load();
      expect(await controller.load(background: true), isNull);
      expect(controller.status, RecordingsLoadStatus.loading);
      expect(harness.api.requests, hasLength(1));
      harness.api.requests.single.complete([_recording('a')]);
      final result = (await foreground)!;
      expect(controller.isCurrent(result), isTrue);
      expect(controller.status, RecordingsLoadStatus.ready);
      expect(_ids(controller.recordings), ['a']);
    },
  );

  test(
    'Hintergrundfehler ersetzt keinen bestehenden Vordergrundfehler',
    () async {
      final foregroundError = await harness.fail();
      final pending = controller.load(background: true);
      final backgroundError = StateError('spaeter Pollfehler');
      harness.api.requests.last.completeError(backgroundError);

      final result = (await pending)!;
      expect(result.error, same(backgroundError));
      expect(controller.status, RecordingsLoadStatus.failed);
      expect(controller.error, same(foregroundError));
      expect(harness.api.requests, hasLength(2));
    },
  );

  test(
    'Entwerten verwirft eine offene Antwort ohne weiteren HTTP-Aufruf',
    () async {
      await harness.succeed([_recording('a')]);
      final pending = controller.load(background: true);
      controller.invalidateLoads();
      harness.api.requests.last.complete([_recording('alt')]);

      expect(await pending, isNull);
      expect(_ids(controller.recordings), ['a']);
      expect(harness.api.requests, hasLength(2));
    },
  );

  test(
    'ab Beginn eines neueren Abrufs ist ein altes Ergebnis nicht mehr aktuell',
    () async {
      final accepted = (await harness.succeed([_recording('a')]))!;
      expect(controller.isCurrent(accepted), isTrue);
      final newer = controller.load();
      expect(controller.isCurrent(accepted), isFalse);
      harness.api.requests.last.complete([]);
      final current = (await newer)!;
      expect(controller.isCurrent(current), isTrue);
    },
  );

  test(
    'bestaetigt geloeschte IDs verschwinden und kehren auch nach Reload nicht zurueck',
    () async {
      final accepted = (await harness.succeed([
        _recording('a'),
        _recording('b'),
      ]))!;
      controller.markDeleted('a');
      expect(controller.isCurrent(accepted), isFalse);
      expect(controller.isDeleted('a'), isTrue);
      expect(controller.isDeleted('b'), isFalse);
      expect(controller.recordingById('a'), isNull);
      expect(_ids(controller.recordings), ['b']);

      await harness.succeed([
        _recording('a'),
        _recording('b'),
        _recording('c'),
      ]);
      expect(_ids(controller.recordings), ['b', 'c']);
      expect(
        harness.client.sends,
        0,
        reason: 'Der Listencontroller sendet kein DELETE.',
      );
    },
  );

  test(
    'eine bestaetigte Loeschung entwertet einen bereits offenen GET',
    () async {
      await harness.succeed([_recording('a')]);
      final pending = controller.load(background: true);
      controller.markDeleted('a');
      harness.api.requests.last.complete([_recording('a'), _recording('neu')]);

      expect(await pending, isNull);
      expect(controller.recordings, isEmpty);
      expect(controller.isDeleted('a'), isTrue);
      await harness.succeed([_recording('a'), _recording('neu')]);
      expect(_ids(controller.recordings), ['neu']);
    },
  );

  test(
    'Listen sind gegen Aenderungen von Aufrufer und API geschuetzt',
    () async {
      final apiRows = [_recording('a')];
      final result = (await harness.succeed(apiRows))!;
      apiRows.add(_recording('nachtraeglich'));
      expect(_ids(controller.recordings), ['a']);
      expect(() => controller.recordings.clear(), throwsUnsupportedError);
      expect(
        () => result.recordings!.add(_recording('fremd')),
        throwsUnsupportedError,
      );
      expect(_ids(controller.recordings), ['a']);
    },
  );

  test(
    'Dispose ignoriert spaeten Erfolg und verhindert weitere Abrufe',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.load();
      harness.disposeController();
      final before = notifications;
      harness.api.requests.single.complete([_recording('a')]);

      expect(await pending, isNull);
      expect(notifications, before);
      expect(controller.recordings, isEmpty);
      expect(await controller.load(), isNull);
      expect(await controller.retry(), isNull);
      expect(harness.api.requests, hasLength(1));
    },
  );

  test(
    'Dispose behandelt auch einen spaeten Fehler ohne Benachrichtigung',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.load();
      harness.disposeController();
      final before = notifications;
      harness.api.requests.single.completeError(StateError('spaet'));

      expect(await pending, isNull);
      expect(notifications, before);
      expect(controller.error, isNull);
    },
  );

  test(
    'Dispose entwertet Ergebnisse und schliesst nicht den gemeinsamen Client',
    () async {
      final result = (await harness.succeed([_recording('a')]))!;
      harness.disposeController();
      expect(controller.isCurrent(result), isFalse);
      expect(harness.client.closes, 0);

      final stillUsable = harness.api.getRecordings();
      harness.api.requests.last.complete([]);
      expect(await stillUsable, isEmpty);
      expect(harness.client.sends, 0);
    },
  );
}
