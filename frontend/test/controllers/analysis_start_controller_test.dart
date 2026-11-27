// Prüft zulässige Analysestarts, die Startsperre und den Umgang mit der
// Startbestätigung.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/recordings_controller.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/recordings_api.dart';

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

/// Erfasst Kennung, Wiederholungsoption und noch ausstehende Antwort eines
/// Startaufrufs.
class _StartCall {
  final String recordingId;
  final bool reanalyze;
  final response = Completer<String?>();

  // Merkt sich Aufnahme-ID und Wiederholungsoption eines angeforderten Analysestarts.
  _StartCall(this.recordingId, {required this.reanalyze});
}

/// Vermerkt Startaufrufe und lässt den Test Bestätigung oder Fehler auslösen.
class _AnalysisApi extends AnalysisApi {
  final calls = <_StartCall>[];
  Object? synchronousError;

  // Konfiguriert die simulierte Analyse-API mit dem HTTP-Client des Tests.
  _AnalysisApi(_Client client)
    : super(client: client, baseUrl: Uri.parse('http://127.0.0.1:8000'));

  // Erfasst Aufnahme und Wiederholungswunsch und lässt den Test Erfolg oder Fehler des Starts
  // auslösen.
  @override
  Future<String?> startAnalysis(String recordingId, {bool reanalyze = false}) {
    final error = synchronousError;
    if (error != null) throw error;
    final call = _StartCall(recordingId, reanalyze: reanalyze);
    calls.add(call);
    return call.response.future;
  }
}

/// Ermöglicht laufende Listenabrufe und Uploads während eines simulierten
/// Analysestarts.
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

  // Hält einen Upload zum Vergleich mit einer zeitgleich gestarteten Analyse offen.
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

// Erzeugt eine bereits hochgeladene Testaufnahme, für die ein Analysestart möglich ist.
Recording _recording(String id) =>
    Recording.fromJson({'id': id, 'filename': '$id.wav', 'status': 'uploaded'});

/// Verbindet den Controller mit Test-APIs und erleichtert das Bestätigen eines
/// Starts.
class _Harness {
  final client = _Client();
  late final recordingsApi = _RecordingsApi(client);
  late final analysisApi = _AnalysisApi(client);
  late final controller = RecordingsController(
    api: recordingsApi,
    analysisApi: analysisApi,
  );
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

  // Startet die Analyse im Controller und bestätigt sie mit der vorgegebenen Versuchs-ID.
  Future<AnalysisStartOutcome?> startSuccessfully(
    String id, {
    bool reanalyze = false,
    String? attempt = 'attempt-a',
  }) {
    final result = controller.startAnalysis(id, reanalyze: reanalyze);
    analysisApi.calls.last.response.complete(attempt);
    return result;
  }
}

// Vergleicht die Fehlerrückmeldung des Controllers und den erwarteten Bedarf zum Nachladen.
void _expectFailure(
  AnalysisStartOutcome? outcome, {
  required String message,
  bool shouldReload = false,
}) {
  expect(outcome, isNotNull);
  expect(outcome!.message, message);
  expect(outcome.shouldReload, shouldReload);
  expect(outcome.analysisToObserve, isNull);
}

// HTTP 202 beendet die Startanfrage. Die Aufnahme bleibt trotzdem für weitere Starts
// gesperrt, bis die Beobachtung den Abschluss des Versuchs erkennt.
void main() {
  late _Harness harness;
  late RecordingsController controller;

  setUp(() {
    harness = _Harness();
    controller = harness.controller;
  });

  tearDown(() => harness.close());

  for (final reanalyze in [false, true]) {
    test(
      'erfolgreiche Aufnahme sendet keinen neuen POST (retry: $reanalyze)',
      () async {
        final loaded = controller.load();
        harness.recordingsApi.gets.last.complete([
          Recording.fromJson({'id': 'a', 'status': 'done'}),
        ]);
        await loaded;
        final pending = controller.startAnalysis('a', reanalyze: reanalyze);
        // Auch gegen die alte Implementierung beendet sich dieser rote Test sauber.
        for (final call in harness.analysisApi.calls) {
          call.response.complete('unexpected');
        }
        expect(await pending, isNull);
        expect(harness.analysisApi.calls, isEmpty);
        expect(controller.isStartingAnalysis('a'), isFalse);
        expect(controller.isAnalysisPending('a'), isFalse);
      },
    );
  }

  test(
    'fehlende Analyse-API startet weder Auftrag noch Benachrichtigung',
    () async {
      final withoutAnalysis = RecordingsController(api: harness.recordingsApi);
      addTearDown(withoutAnalysis.dispose);
      var notifications = 0;
      withoutAnalysis.addListener(() => notifications++);

      expect(await withoutAnalysis.startAnalysis('a'), isNull);
      expect(withoutAnalysis.isStartingAnalysis('a'), isFalse);
      expect(notifications, 0);
      expect(harness.analysisApi.calls, isEmpty);
      expect(harness.recordingsApi.gets, isEmpty);
      expect(harness.client.sends, 0);
    },
  );

  test(
    'bestaetigt geloeschte Aufnahme darf keinen Startauftrag erhalten',
    () async {
      controller.markDeleted('a');
      var notifications = 0;
      controller.addListener(() => notifications++);

      expect(await controller.startAnalysis('a'), isNull);
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.analysisApi.calls, isEmpty);
      expect(notifications, 0);
    },
  );

  test(
    'sperrt synchron und gibt eine bestaetigte Erstanalysenquittung zurueck',
    () async {
      final busyStates = <bool>[];
      controller.addListener(
        () => busyStates.add(controller.isStartingAnalysis('a')),
      );
      expect(controller.isStartingAnalysis('a'), isFalse);

      final pending = controller.startAnalysis('a');
      expect(controller.isStartingAnalysis('a'), isTrue);
      expect(busyStates.last, isTrue);
      final call = harness.analysisApi.calls.single;
      expect(call.recordingId, 'a');
      expect(call.reanalyze, isFalse);
      call.response.complete('attempt-a');

      final outcome = (await pending)!;
      expect(outcome.message, 'Analyse eingereiht');
      expect(outcome.shouldReload, isFalse);
      expect(outcome.analysisToObserve, (
        recordingId: 'a',
        analysisAttemptId: 'attempt-a',
        reanalyze: false,
      ));
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(busyStates.last, isFalse);
      expect(harness.recordingsApi.gets, isEmpty);
      expect(harness.recordingsApi.uploads, isEmpty);
      expect(harness.client.sends, 0);
    },
  );

  test(
    'uebergibt reanalyze und die zugehoerige Kennung unveraendert',
    () async {
      final outcome = (await harness.startSuccessfully(
        'wald',
        reanalyze: true,
        attempt: 'attempt-neu',
      ))!;
      expect(harness.analysisApi.calls.single.recordingId, 'wald');
      expect(harness.analysisApi.calls.single.reanalyze, isTrue);
      expect(outcome.analysisToObserve, (
        recordingId: 'wald',
        analysisAttemptId: 'attempt-neu',
        reanalyze: true,
      ));
      expect(outcome.shouldReload, isFalse);
    },
  );

  test(
    'aeltere Erfolgsantwort ohne Kennung bleibt als Beobachtungsauftrag erhalten',
    () async {
      final outcome = (await harness.startSuccessfully(
        'a',
        reanalyze: true,
        attempt: null,
      ))!;
      expect(outcome.message, 'Analyse eingereiht');
      expect(outcome.analysisToObserve, (
        recordingId: 'a',
        analysisAttemptId: null,
        reanalyze: true,
      ));
    },
  );

  test(
    'mehrfache Starts derselben ID senden waehrend POST nur einen Auftrag',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final first = controller.startAnalysis('a');
      final before = notifications;

      expect(await controller.startAnalysis('a'), isNull);
      expect(await controller.startAnalysis('a', reanalyze: true), isNull);
      expect(harness.analysisApi.calls, hasLength(1));
      expect(notifications, before);
      expect(controller.isStartingAnalysis('a'), isTrue);
      harness.analysisApi.calls.single.response.complete('attempt-a');
      await first;
    },
  );

  test(
    'verschiedene IDs duerfen parallel starten und geben ihre Sperren getrennt frei',
    () async {
      final first = controller.startAnalysis('a');
      final second = controller.startAnalysis('b', reanalyze: true);
      expect(harness.analysisApi.calls, hasLength(2));
      expect(controller.isStartingAnalysis('a'), isTrue);
      expect(controller.isStartingAnalysis('b'), isTrue);

      harness.analysisApi.calls[1].response.complete('attempt-b');
      final secondOutcome = (await second)!;
      expect(secondOutcome.analysisToObserve!.recordingId, 'b');
      expect(controller.isStartingAnalysis('a'), isTrue);
      expect(controller.isStartingAnalysis('b'), isFalse);
      harness.analysisApi.calls[0].response.complete('attempt-a');
      final firstOutcome = (await first)!;
      expect(firstOutcome.analysisToObserve!.recordingId, 'a');
      expect(controller.isStartingAnalysis('a'), isFalse);
    },
  );

  test(
    'Timeout fordert Nachlesen an ohne GET oder automatischen zweiten POST',
    () async {
      final pending = controller.startAnalysis('a');
      harness.analysisApi.calls.single.response.completeError(
        const ApiTimeoutException('Annahme des Auftrags unklar'),
      );
      _expectFailure(
        await pending,
        message: 'Annahme des Auftrags unklar',
        shouldReload: true,
      );
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.recordingsApi.gets, isEmpty);
      expect(harness.analysisApi.calls, hasLength(1));
      expect(harness.client.sends, 0);
    },
  );

  test(
    'API-Fehlermeldung bleibt erhalten und ein neuer Versuch wird moeglich',
    () async {
      final first = controller.startAnalysis('a');
      harness.analysisApi.calls.single.response.completeError(
        const AnalysisApiException(
          statusCode: 409,
          message: 'Analyse bereits aktiv',
        ),
      );
      _expectFailure(await first, message: 'Analyse bereits aktiv');
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.recordingsApi.gets, isEmpty);

      final next = await harness.startSuccessfully(
        'a',
        attempt: 'attempt-retry',
      );
      expect(next!.message, 'Analyse eingereiht');
      expect(harness.analysisApi.calls, hasLength(2));
    },
  );

  test('allgemeiner Verbindungsfehler erhaelt die bekannte Meldung', () async {
    final pending = controller.startAnalysis('a');
    harness.analysisApi.calls.single.response.completeError(
      StateError('offline'),
    );
    _expectFailure(
      await pending,
      message: 'Verbindung zum Backend fehlgeschlagen',
    );
    expect(controller.isStartingAnalysis('a'), isFalse);
    expect(harness.recordingsApi.gets, isEmpty);
  });

  test(
    'synchroner API-Fehler wird abgefangen und gibt die Startsperre frei',
    () async {
      harness.analysisApi.synchronousError = StateError('vor Future geworfen');
      final outcome = await controller.startAnalysis('a');
      _expectFailure(outcome, message: 'Verbindung zum Backend fehlgeschlagen');
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.recordingsApi.gets, isEmpty);
    },
  );

  test(
    'nach Dispose werden weder Auftrag noch Benachrichtigung gestartet',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      harness.disposeController();
      final before = notifications;

      expect(await controller.startAnalysis('a'), isNull);
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.analysisApi.calls, isEmpty);
      expect(notifications, before);
    },
  );

  test('Dispose verwirft spaeten Erfolg ohne Client zu schliessen', () async {
    var notifications = 0;
    controller.addListener(() => notifications++);
    final pending = controller.startAnalysis('a');
    expect(harness.analysisApi.calls, hasLength(1));
    harness.disposeController();
    final before = notifications;
    harness.analysisApi.calls.single.response.complete('attempt-a');

    expect(await pending, isNull);
    expect(controller.isStartingAnalysis('a'), isFalse);
    expect(notifications, before);
    expect(harness.recordingsApi.gets, isEmpty);
    expect(harness.client.closes, 0);
    final sharedApiStillUsable = harness.recordingsApi.getRecordings();
    harness.recordingsApi.gets.single.complete([]);
    expect(await sharedApiStillUsable, isEmpty);
  });

  test(
    'Dispose verwirft auch spaeten Fehler ohne neue Benachrichtigung',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.startAnalysis('a');
      harness.disposeController();
      final before = notifications;
      harness.analysisApi.calls.single.response.completeError(
        const ApiTimeoutException('spaeter Timeout'),
      );

      expect(await pending, isNull);
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(notifications, before);
      expect(harness.recordingsApi.gets, isEmpty);
    },
  );

  test(
    'waehrend Start bestaetigte Loeschung verwirft spaeten Erfolg',
    () async {
      final pending = controller.startAnalysis('a');
      controller.markDeleted('a');
      harness.analysisApi.calls.single.response.complete('attempt-a');

      expect(await pending, isNull);
      expect(controller.isDeleted('a'), isTrue);
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.recordingsApi.gets, isEmpty);
    },
  );

  test(
    'waehrend Start bestaetigte Loeschung verwirft auch spaete Fehlermeldung',
    () async {
      final pending = controller.startAnalysis('a');
      controller.markDeleted('a');
      harness.analysisApi.calls.single.response.completeError(
        const AnalysisApiException(
          statusCode: 404,
          message: 'Aufnahme entfernt',
        ),
      );

      expect(await pending, isNull);
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(harness.recordingsApi.gets, isEmpty);
    },
  );

  test(
    'Analysestart entwertet keine bereits akzeptierte Listenquittung',
    () async {
      final load = controller.load();
      harness.recordingsApi.gets.single.complete([_recording('a')]);
      final accepted = (await load)!;
      final pending = controller.startAnalysis('a');
      expect(controller.isCurrent(accepted), isTrue);
      expect(controller.status, RecordingsLoadStatus.ready);
      harness.analysisApi.calls.single.response.complete('attempt-a');
      final outcome = (await pending)!;

      expect(controller.isCurrent(accepted), isTrue);
      expect(controller.recordings.single.id, 'a');
      expect(outcome.analysisToObserve!.analysisAttemptId, 'attempt-a');
      expect(harness.recordingsApi.gets, hasLength(1));
    },
  );

  test(
    'paralleler GET und Start bleiben als unabhaengige Quittungen nutzbar',
    () async {
      final load = controller.load();
      final start = controller.startAnalysis('a');
      harness.recordingsApi.gets.single.complete([_recording('b')]);
      final accepted = (await load)!;
      expect(controller.isCurrent(accepted), isTrue);
      expect(controller.isStartingAnalysis('a'), isTrue);
      harness.analysisApi.calls.single.response.complete('attempt-a');
      final outcome = (await start)!;

      expect(controller.isCurrent(accepted), isTrue);
      expect(controller.recordings.single.id, 'b');
      expect(outcome.analysisToObserve!.recordingId, 'a');
      expect(harness.recordingsApi.gets, hasLength(1));
      expect(harness.client.sends, 0);
    },
  );

  test('Upload und Analysestart sperren und beenden einander nicht', () async {
    final upload = controller.upload(
      pickAudioFile: () async => (filename: 'b.wav', bytes: [1, 2, 3]),
    );
    await Future<void>.value();
    expect(controller.isUploading, isTrue);
    expect(harness.recordingsApi.uploads, hasLength(1));
    final start = controller.startAnalysis('a');
    expect(controller.isStartingAnalysis('a'), isTrue);

    harness.analysisApi.calls.single.response.complete('attempt-a');
    final started = (await start)!;
    expect(started.analysisToObserve!.recordingId, 'a');
    expect(controller.isStartingAnalysis('a'), isFalse);
    expect(controller.isUploading, isTrue);
    harness.recordingsApi.uploads.single.complete(
      RecordingUploadResult.fromJson({
        'id': 'b',
        'status': 'uploaded',
        'analysis_status': 'not_queued',
      }),
    );
    final uploaded = (await upload)!;
    expect(uploaded.shouldReload, isTrue);
    expect(controller.isUploading, isFalse);
    expect(harness.recordingsApi.gets, isEmpty);
  });

  test(
    'angenommene Analyse bleibt nach Freigabe der HTTP-Sperre weiter geschützt',
    () async {
      await harness.startSuccessfully('a');
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(controller.isAnalysisPending('a'), isTrue);

      expect(await controller.startAnalysis('a', reanalyze: true), isNull);
      expect(harness.analysisApi.calls, hasLength(1));
      expect(controller.isStartingAnalysis('a'), isFalse);
      expect(controller.isAnalysisPending('a'), isTrue);
      expect(harness.recordingsApi.gets, isEmpty);
    },
  );
}
