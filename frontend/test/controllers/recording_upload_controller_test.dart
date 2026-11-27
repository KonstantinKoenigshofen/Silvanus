// Prüft Dateiauswahl, Uploadsperre und Verarbeitung der Upload- und
// Analysebestätigung.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/recordings_controller.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/audio_file_picker.dart';
import 'package:frontend/services/recordings_api.dart';

const AudioFileSelection _selection = (filename: 'wald.wav', bytes: [1, 2, 3]);
const _notQueuedMessage =
    'Aufnahme gespeichert. Die Analyse konnte nicht '
    'eingereiht werden. Bitte später erneut starten.';
const _tooLargeMessage = 'Die Datei ist zu groß (maximal 50 MiB).';
const _genericMessage = 'Upload fehlgeschlagen.';

// Erstellt eine Uploadbestätigung mit wählbarem Analysezustand und Versuchskennung.
RecordingUploadResult _uploaded({
  String analysisStatus = 'queued',
  String? attempt = 'attempt-wald',
}) => RecordingUploadResult.fromJson({
  'id': 'wald',
  'status': 'uploaded',
  'analysis_status': analysisStatus,
  'analysis_attempt_id': attempt,
});

// Erstellt eine hochgeladene Aufnahme als Beispiel für den nachzuladenden Bestand.
Recording _recording(String id) =>
    Recording.fromJson({'id': id, 'filename': '$id.wav', 'status': 'uploaded'});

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

/// Hält Dateiname, Bytes und ausstehende Bestätigung eines Uploadaufrufs fest.
class _UploadCall {
  final String filename;
  final List<int> bytes;
  final response = Completer<RecordingUploadResult>();

  // Merkt sich die übergebene Datei für die spätere Bestätigung des simulierten Uploads.
  _UploadCall({required this.filename, required this.bytes});
}

/// Lässt den Test entscheiden, wann Listenabruf und Upload abgeschlossen
/// werden.
class _Api extends RecordingsApi {
  final gets = <Completer<List<Recording>>>[];
  final uploads = <_UploadCall>[];

  // Bindet die simulierten Uploads und Listenabrufe an den Testclient.
  _Api(_Client client) : super(client: client);

  // Erfasst den Listenabruf und lässt den Test dessen Ergebnis oder Fehler liefern.
  @override
  Future<List<Recording>> getRecordings() {
    final response = Completer<List<Recording>>();
    gets.add(response);
    return response.future;
  }

  // Zeichnet den Upload auf und überlässt die ausstehende Bestätigung dem Test.
  @override
  Future<RecordingUploadResult> uploadRecording({
    required String filename,
    required List<int> bytes,
  }) {
    final call = _UploadCall(filename: filename, bytes: bytes);
    uploads.add(call);
    return call.response.future;
  }
}

/// Verbindet den Controller mit der Test-API und spielt bestätigte Uploads
/// durch.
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

  // Spielt eine Dateiauswahl und einen erfolgreichen Upload über den Controller durch.
  Future<RecordingUploadOutcome?> uploadSuccessfully({
    String analysisStatus = 'queued',
    String? attempt = 'attempt-wald',
  }) async {
    final future = controller.upload(pickAudioFile: () async => _selection);
    await Future<void>.value();
    api.uploads.last.response.complete(
      _uploaded(analysisStatus: analysisStatus, attempt: attempt),
    );
    return future;
  }
}

// Vergleicht die Fehlerrückmeldung des Controllers und den erwarteten Bedarf zum Nachladen.
void _expectFailure(
  RecordingUploadOutcome? outcome, {
  required String message,
  bool shouldReload = false,
}) {
  expect(outcome, isNotNull);
  expect(outcome!.message, message);
  expect(outcome.shouldReload, shouldReload);
  expect(outcome.analysisToObserve, isNull);
}

// Auswahl, Upload und automatische Analyse sind drei getrennte Schritte. Ein
// Abbruch im Dateidialog und ein Timeout nach dem Senden haben unterschiedliche Folgen.
void main() {
  late _Harness harness;
  late RecordingsController controller;

  setUp(() {
    harness = _Harness();
    controller = harness.controller;
  });

  tearDown(() => harness.close());

  test('fehlender Picker startet weder Ladezustand noch Anfrage', () async {
    var notifications = 0;
    controller.addListener(() => notifications++);
    expect(controller.isUploading, isFalse);
    expect(await controller.upload(), isNull);
    expect(controller.isUploading, isFalse);
    expect(harness.api.uploads, isEmpty);
    expect(harness.api.gets, isEmpty);
    expect(notifications, 0);
  });

  test(
    'sperrt vor dem Picker und quittiert Upload samt Beobachtungskennung',
    () async {
      final selection = Completer<AudioFileSelection?>();
      final busyStates = <bool>[];
      var busyDuringPicker = false;
      controller.addListener(() => busyStates.add(controller.isUploading));

      final future = controller.upload(
        pickAudioFile: () {
          busyDuringPicker = controller.isUploading;
          return selection.future;
        },
      );
      expect(controller.isUploading, isTrue);
      expect(busyDuringPicker, isTrue);
      expect(busyStates.last, isTrue);
      expect(harness.api.uploads, isEmpty);

      selection.complete(_selection);
      await Future<void>.value();
      final call = harness.api.uploads.single;
      expect(call.filename, 'wald.wav');
      expect(call.bytes, [1, 2, 3]);
      expect(controller.isUploading, isTrue);
      call.response.complete(_uploaded());

      final outcome = (await future)!;
      expect(outcome.shouldReload, isTrue);
      expect(outcome.message, isNull);
      expect(outcome.analysisToObserve, (
        recordingId: 'wald',
        analysisAttemptId: 'attempt-wald',
      ));
      expect(controller.isUploading, isFalse);
      expect(busyStates.last, isFalse);
      expect(harness.api.gets, isEmpty);
      expect(harness.client.sends, 0);
    },
  );

  test('Abbruch gibt die Sperre frei und erlaubt eine neue Auswahl', () async {
    expect(await controller.upload(pickAudioFile: () async => null), isNull);
    expect(controller.isUploading, isFalse);
    expect(harness.api.uploads, isEmpty);

    final outcome = await harness.uploadSuccessfully();
    expect(outcome!.shouldReload, isTrue);
    expect(harness.api.uploads, hasLength(1));
  });

  test(
    'Doppelaufrufe waehrend der Auswahl oeffnen keinen zweiten Picker',
    () async {
      final selection = Completer<AudioFileSelection?>();
      var pickerCalls = 0;
      // Lässt das Ergebnis der Dateiauswahl offen und zählt, wie oft der Picker gestartet wird.
      Future<AudioFileSelection?> pick() {
        pickerCalls++;
        return selection.future;
      }

      final first = controller.upload(pickAudioFile: pick);
      expect(await controller.upload(pickAudioFile: pick), isNull);
      expect(await controller.upload(pickAudioFile: pick), isNull);
      expect(pickerCalls, 1);
      expect(harness.api.uploads, isEmpty);
      selection.complete(null);
      expect(await first, isNull);
      expect(controller.isUploading, isFalse);
    },
  );

  test('Doppelaufruf waehrend POST sendet keine zweite Datei', () async {
    var pickerCalls = 0;
    // Liefert die simulierte Dateiauswahl und zählt Aufrufe während des offenen Uploads.
    Future<AudioFileSelection?> pick() async {
      pickerCalls++;
      return _selection;
    }

    final first = controller.upload(pickAudioFile: pick);
    await Future<void>.value();
    expect(harness.api.uploads, hasLength(1));
    expect(await controller.upload(pickAudioFile: pick), isNull);
    expect(pickerCalls, 1);
    expect(harness.api.uploads, hasLength(1));
    harness.api.uploads.single.response.complete(_uploaded());
    await first;
    expect(controller.isUploading, isFalse);
  });

  test('not_queued quittiert Speicherung mit bekannter Warnung', () async {
    final outcome = (await harness.uploadSuccessfully(
      analysisStatus: 'not_queued',
    ))!;
    expect(outcome.shouldReload, isTrue);
    expect(outcome.message, _notQueuedMessage);
    expect(outcome.analysisToObserve, isNull);
  });

  for (final attempt in <String?>[null, '']) {
    test(
      'queued ohne nutzbare Kennung $attempt startet keine Beobachtung',
      () async {
        final outcome = (await harness.uploadSuccessfully(attempt: attempt))!;
        expect(outcome.shouldReload, isTrue);
        expect(outcome.message, isNull);
        expect(outcome.analysisToObserve, isNull);
      },
    );
  }

  test('unbekannter Analysestatus erfindet keine Beobachtung', () async {
    final outcome = (await harness.uploadSuccessfully(
      analysisStatus: 'future-status',
    ))!;
    expect(outcome.shouldReload, isTrue);
    expect(outcome.message, isNull);
    expect(outcome.analysisToObserve, isNull);
  });

  test('Groessenfehler im Picker braucht keinen Serverabgleich', () async {
    final outcome = await controller.upload(
      pickAudioFile: () async => throw const RecordingTooLargeException(),
    );
    _expectFailure(outcome, message: _tooLargeMessage);
    expect(controller.isUploading, isFalse);
    expect(harness.api.uploads, isEmpty);
    expect(harness.api.gets, isEmpty);
  });

  test('Groessenfehler der API gibt Sperre frei und bleibt ohne GET', () async {
    final future = controller.upload(pickAudioFile: () async => _selection);
    await Future<void>.value();
    harness.api.uploads.single.response.completeError(
      const RecordingTooLargeException(),
    );
    _expectFailure(await future, message: _tooLargeMessage);
    expect(controller.isUploading, isFalse);
    expect(harness.api.gets, isEmpty);
  });

  test(
    'Picker-Timeout meldet Auswahlfehler ohne unklaren Serverauftrag',
    () async {
      final outcome = await controller.upload(
        pickAudioFile: () async =>
            throw const ApiTimeoutException('Picker zu langsam'),
      );
      _expectFailure(outcome, message: _genericMessage);
      expect(harness.api.uploads, isEmpty);
      expect(harness.api.gets, isEmpty);
      expect(controller.isUploading, isFalse);
    },
  );

  test(
    'POST-Timeout fordert Nachlesen an ohne selbst erneut zu senden',
    () async {
      final future = controller.upload(pickAudioFile: () async => _selection);
      await Future<void>.value();
      harness.api.uploads.single.response.completeError(
        const ApiTimeoutException('Uploadantwort blieb aus'),
      );
      _expectFailure(
        await future,
        message: 'Uploadantwort blieb aus',
        shouldReload: true,
      );
      expect(controller.isUploading, isFalse);
      expect(harness.api.uploads, hasLength(1));
      expect(harness.api.gets, isEmpty);
      expect(harness.client.sends, 0);
    },
  );

  test('allgemeiner Pickerfehler wird verstaendlich quittiert', () async {
    final outcome = await controller.upload(
      pickAudioFile: () => throw StateError('Dateidialog fehlgeschlagen'),
    );
    _expectFailure(outcome, message: _genericMessage);
    expect(controller.isUploading, isFalse);
    expect(harness.api.uploads, isEmpty);
  });

  test('POST-Fehler erlaubt danach einen neuen erfolgreichen Upload', () async {
    final first = controller.upload(pickAudioFile: () async => _selection);
    await Future<void>.value();
    harness.api.uploads.single.response.completeError(StateError('offline'));
    _expectFailure(await first, message: _genericMessage);
    expect(controller.isUploading, isFalse);
    expect(harness.api.gets, isEmpty);

    final outcome = (await harness.uploadSuccessfully())!;
    expect(outcome.shouldReload, isTrue);
    expect(harness.api.uploads, hasLength(2));
    expect(controller.isUploading, isFalse);
  });

  test('nach Dispose wird kein Picker mehr aufgerufen', () async {
    var pickerCalls = 0;
    harness.disposeController();
    final outcome = await controller.upload(
      pickAudioFile: () async {
        pickerCalls++;
        return _selection;
      },
    );
    expect(outcome, isNull);
    expect(pickerCalls, 0);
    expect(harness.api.uploads, isEmpty);
    expect(controller.isUploading, isFalse);
  });

  test(
    'Dispose waehrend Picker verhindert POST und spaete Benachrichtigung',
    () async {
      final selection = Completer<AudioFileSelection?>();
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.upload(pickAudioFile: () => selection.future);
      expect(controller.isUploading, isTrue);
      harness.disposeController();
      final before = notifications;
      selection.complete(_selection);

      expect(await pending, isNull);
      expect(harness.api.uploads, isEmpty);
      expect(controller.isUploading, isFalse);
      expect(notifications, before);
    },
  );

  test(
    'Dispose waehrend POST verwirft Erfolg und setzt intern busy zurueck',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.upload(pickAudioFile: () async => _selection);
      await Future<void>.value();
      expect(harness.api.uploads, hasLength(1));
      harness.disposeController();
      final before = notifications;
      harness.api.uploads.single.response.complete(_uploaded());

      expect(await pending, isNull);
      expect(controller.isUploading, isFalse);
      expect(notifications, before);
      expect(harness.api.gets, isEmpty);
    },
  );

  test('Dispose waehrend POST verwirft auch einen spaeten Fehler', () async {
    var notifications = 0;
    controller.addListener(() => notifications++);
    final pending = controller.upload(pickAudioFile: () async => _selection);
    await Future<void>.value();
    harness.disposeController();
    final before = notifications;
    harness.api.uploads.single.response.completeError(
      const ApiTimeoutException('spaeter Timeout'),
    );

    expect(await pending, isNull);
    expect(controller.isUploading, isFalse);
    expect(notifications, before);
    expect(harness.api.gets, isEmpty);
  });

  test(
    'Upload laesst eine bereits akzeptierte Listenquittung aktuell',
    () async {
      final load = controller.load();
      harness.api.gets.single.complete([_recording('alt')]);
      final accepted = (await load)!;
      final pending = controller.upload(pickAudioFile: () async => _selection);
      expect(controller.isCurrent(accepted), isTrue);
      await Future<void>.value();
      harness.api.uploads.single.response.complete(_uploaded());
      final outcome = (await pending)!;

      expect(outcome.shouldReload, isTrue);
      expect(controller.isCurrent(accepted), isTrue);
      expect(controller.status, RecordingsLoadStatus.ready);
      expect(controller.recordings.single.id, 'alt');
      expect(harness.api.gets, hasLength(1));
    },
  );

  test(
    'paralleler GET bleibt gueltig und Uploadquittung bleibt zusaetzlich nutzbar',
    () async {
      final load = controller.load();
      final upload = controller.upload(pickAudioFile: () async => _selection);
      await Future<void>.value();
      harness.api.gets.single.complete([_recording('b')]);
      final accepted = (await load)!;
      expect(controller.isUploading, isTrue);
      expect(controller.isCurrent(accepted), isTrue);
      harness.api.uploads.single.response.complete(_uploaded());
      final outcome = (await upload)!;

      expect(controller.isCurrent(accepted), isTrue);
      expect(controller.recordings.single.id, 'b');
      expect(outcome.shouldReload, isTrue);
      expect(outcome.analysisToObserve, (
        recordingId: 'wald',
        analysisAttemptId: 'attempt-wald',
      ));
      expect(harness.api.gets, hasLength(1));
      expect(harness.client.sends, 0);
    },
  );

  test(
    'Upload und Dispose schliessen den gemeinsamen HTTP-Client nicht',
    () async {
      final pending = controller.upload(pickAudioFile: () async => _selection);
      await Future<void>.value();
      harness.disposeController();
      harness.api.uploads.single.response.complete(_uploaded());
      expect(await pending, isNull);
      expect(harness.client.closes, 0);

      final stillUsable = harness.api.getRecordings();
      harness.api.gets.single.complete([]);
      expect(await stillUsable, isEmpty);
    },
  );
}
