import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/recordings_controller.dart';
import 'package:frontend/models/analysis_results.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/recordings_api.dart';

const _genericError = 'Analyseergebnisse konnten nicht angezeigt werden';

AnalysisResults _snapshot(
  String id, {
  String status = 'done',
  String resultsState = 'current',
  bool includeRecordingId = true,
}) => AnalysisResults.fromJson({
  if (includeRecordingId) 'recording_id': id,
  'status': status,
  'results_state': resultsState,
  'last_successful_analysis_at': '2026-10-20T17:16:59+00:00',
  'detections': [
    {
      'species_name': 'Turdus merula_Eurasian Blackbird',
      'start_seconds': 0,
      'end_seconds': 3.0,
      'confidence': 0.83,
    },
  ],
});

Recording _row(
  String id, {
  String status = 'done',
  String? current,
  String? completed,
}) => Recording.fromJson({
  'id': id,
  'filename': '$id.wav',
  'status': status,
  'current_analysis_attempt_id': current,
  'last_completed_analysis_attempt_id': completed,
});

class _Client extends http.BaseClient {
  int sends = 0;
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    return Future.error(StateError('Unerwarteter HTTP-Aufruf'));
  }

  @override
  void close() {
    closes++;
    super.close();
  }
}

class _ResultsCall {
  final String id;
  final response = Completer<AnalysisResults>();

  _ResultsCall(this.id);
}

class _AnalysisApi extends AnalysisApi {
  final results = <_ResultsCall>[];
  int resultCalls = 0;
  int starts = 0;
  Object? synchronousError;

  _AnalysisApi(_Client client)
    : super(client: client, baseUrl: Uri.parse('http://127.0.0.1:8000'));

  @override
  Future<AnalysisResults> getDetections(String id) {
    resultCalls++;
    final error = synchronousError;
    if (error != null) throw error;
    final call = _ResultsCall(id);
    results.add(call);
    return call.response.future;
  }

  @override
  Future<String?> startAnalysis(String id, {bool reanalyze = false}) async {
    starts++;
    return 'unexpected-start';
  }
}

class _RecordingsApi extends RecordingsApi {
  final gets = <Completer<List<Recording>>>[];
  final deletes = <Completer<void>>[];
  int uploads = 0;

  _RecordingsApi(_Client client) : super(client: client);

  @override
  Future<List<Recording>> getRecordings() {
    final response = Completer<List<Recording>>();
    gets.add(response);
    return response.future;
  }

  @override
  Future<void> deleteRecording(String id) {
    final response = Completer<void>();
    deletes.add(response);
    return response.future;
  }

  @override
  Future<RecordingUploadResult> uploadRecording({
    required String filename,
    required List<int> bytes,
  }) {
    uploads++;
    return Future.error(StateError('Unerwarteter Upload'));
  }
}

class _Harness {
  final client = _Client();
  late final api = _RecordingsApi(client);
  late final analysisApi = _AnalysisApi(client);
  late final controller = RecordingsController(
    api: api,
    analysisApi: analysisApi,
  );
  bool _disposed = false;

  void disposeController() {
    if (_disposed) return;
    _disposed = true;
    controller.dispose();
  }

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

_ResultsCall _openResults(_Harness h) {
  expect(
    h.analysisApi.results,
    isNotEmpty,
    reason: 'Der angeforderte Ergebnis-GET muss begonnen haben.',
  );
  final call = h.analysisApi.results.last;
  expect(call.response.isCompleted, isFalse);
  return call;
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

Future<void> _withController(
  WidgetTester tester,
  Future<void> Function(_Harness h) check,
) async {
  final h = _Harness();
  try {
    await check(h);
  } finally {
    h.disposeController();
    for (final call in h.analysisApi.results) {
      if (!call.response.isCompleted) {
        call.response.completeError(StateError('Test beendet'));
      }
    }
    for (final response in h.api.gets) {
      if (!response.isCompleted) response.complete([]);
    }
    for (final response in h.api.deletes) {
      if (!response.isCompleted) response.complete();
    }
    await _flush(tester);
    h.client.close();
  }
}

Future<AnalysisResultsOutcome> _successfulResult(
  WidgetTester tester,
  _Harness h,
  String id,
) async {
  final pending = h.controller.loadResults(id);
  _openResults(h).response.complete(_snapshot(id));
  final outcome = await pending;
  expect(outcome, isNotNull);
  await _flush(tester);
  return outcome!;
}

void _expectError(AnalysisResultsOutcome? outcome, String message) {
  expect(outcome, isNotNull);
  expect(outcome!.results, isNull);
  expect(outcome.message, message);
}

// Eine Löschung kann beginnen, während die Treffer noch geladen werden. Die Tests
// vertauschen die Reihenfolge und prüfen, ob das Ergebnis noch angezeigt werden darf.
void main() {
  testWidgets('fehlende Analyse-API liefert keine Ergebnisaktion', (
    tester,
  ) async {
    await _withController(tester, (h) async {
      final withoutAnalysis = RecordingsController(api: h.api);
      try {
        var notifications = 0;
        withoutAnalysis.addListener(() => notifications++);
        expect(await withoutAnalysis.loadResults('a'), isNull);
        expect(h.analysisApi.resultCalls, 0);
        expect(h.api.gets, isEmpty);
        expect(notifications, 0);
      } finally {
        withoutAnalysis.dispose();
      }
    });
  });

  testWidgets(
    'Loeschzustand, geloeschte IDs und Dispose sperren neue Ergebnis-GETs',
    (tester) async {
      await _withController(tester, (h) async {
        h.controller.markDeleted('a');
        expect(await h.controller.loadResults('a'), isNull);
        final confirmation = Completer<bool?>();
        final deletion = h.controller.deleteRecording(
          _row('b'),
          confirm: (_) => confirmation.future,
        );
        expect(h.controller.isDeleting('b'), isTrue);
        expect(await h.controller.loadResults('b'), isNull);
        expect(h.analysisApi.resultCalls, 0);
        h.disposeController();
        confirmation.complete(false);
        expect(await deletion, isNull);
        expect(await h.controller.loadResults('c'), isNull);
        expect(h.analysisApi.resultCalls, 0);
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'liefert typisierten Ergebnissnapshot unabhaengig vom Listenstatus',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [_row('a')]);
        final future = h.controller.loadResults('a');
        final call = _openResults(h);
        expect(call.id, 'a');
        final expected = _snapshot(
          'a',
          status: 'processing',
          resultsState: 'previous',
        );
        call.response.complete(expected);
        final outcome = (await future)!;

        expect(outcome.results, same(expected));
        expect(outcome.message, isNull);
        expect(outcome.results!.status, RecordingStatus.processing);
        expect(outcome.results!.resultsState, AnalysisResultsState.previous);
        expect(
          outcome.results!.detections.single.speciesName,
          contains('Turdus'),
        );
        expect(h.controller.isCurrentResults(outcome), isTrue);
        expect(h.controller.recordingById('a')!.status, RecordingStatus.done);
        expect(h.controller.isAnalysisPending('a'), isFalse);
        expect(h.api.gets, hasLength(1));
        expect(h.api.uploads, 0);
        expect(h.analysisApi.starts, 0);
        expect(h.client.sends, 0);
      });
    },
  );

  testWidgets(
    'Timeout und Backendfehler behalten ihre Meldung ohne Wiederholung',
    (tester) async {
      await _withController(tester, (h) async {
        final errors = <({Object error, String message})>[
          (
            error: const ApiTimeoutException('Ergebnisantwort blieb aus'),
            message: 'Ergebnisantwort blieb aus',
          ),
          (
            error: const AnalysisApiException(
              statusCode: 404,
              message: 'Aufnahme nicht gefunden',
            ),
            message: 'Aufnahme nicht gefunden',
          ),
        ];
        for (final failure in errors) {
          final pending = h.controller.loadResults('a');
          _openResults(h).response.completeError(failure.error);
          final outcome = await pending;
          _expectError(outcome, failure.message);
          expect(h.controller.isCurrentResults(outcome!), isTrue);
        }
        await tester.pump(const Duration(seconds: 6));
        await _flush(tester);
        expect(h.analysisApi.resultCalls, 2);
        expect(h.analysisApi.starts, 0);
        expect(h.api.gets, isEmpty);
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'Format- und sonstige Fehler liefern die bestehende allgemeine Meldung',
    (tester) async {
      await _withController(tester, (h) async {
        for (final error in <Object>[
          const FormatException('Ungueltiger Ergebnissnapshot'),
          StateError('Verbindung unterbrochen'),
        ]) {
          final pending = h.controller.loadResults('a');
          _openResults(h).response.completeError(error);
          final outcome = await pending;
          _expectError(outcome, _genericError);
          expect(h.controller.isCurrentResults(outcome!), isTrue);
        }
        expect(h.analysisApi.resultCalls, 2);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'synchroner API-Fehler wird ebenfalls als Ergebnismeldung verarbeitet',
    (tester) async {
      await _withController(tester, (h) async {
        h.analysisApi.synchronousError = StateError('Vor Future geworfen');
        final outcome = await h.controller.loadResults('a');
        _expectError(outcome, _genericError);
        expect(h.controller.isCurrentResults(outcome!), isTrue);
        expect(h.analysisApi.resultCalls, 1);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'abgebrochener Loeschdialog entwertet spaeten Erfolg auch ohne Payload-ID',
    (tester) async {
      await _withController(tester, (h) async {
        final pending = h.controller.loadResults('a');
        final old = _openResults(h);
        final confirmation = Completer<bool?>();
        final deletion = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        expect(h.controller.isDeleting('a'), isTrue);
        expect(await h.controller.loadResults('a'), isNull);
        expect(h.analysisApi.resultCalls, 1);
        confirmation.complete(false);
        expect(await deletion, isNull);
        expect(h.controller.isDeleting('a'), isFalse);

        old.response.complete(_snapshot('a', includeRecordingId: false));
        expect(await pending, isNull);
        expect(h.api.deletes, isEmpty);
        expect(h.api.gets, isEmpty);
      });
    },
  );

  testWidgets(
    'abgebrochener Loeschdialog verwirft auch spaete Fehlermeldungen',
    (tester) async {
      await _withController(tester, (h) async {
        for (final error in <Object>[
          const ApiTimeoutException('Zu spaet'),
          const AnalysisApiException(
            statusCode: 503,
            message: 'Alter Serverfehler',
          ),
        ]) {
          final pending = h.controller.loadResults('a');
          final old = _openResults(h);
          final deletion = await h.controller.deleteRecording(
            _row('a'),
            confirm: (_) async => false,
          );
          expect(deletion, isNull);
          old.response.completeError(error);
          expect(await pending, isNull);
        }
        expect(h.analysisApi.resultCalls, 2);
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'bereits gelieferter Erfolg ist schon beim Loeschbeginn ungueltig',
    (tester) async {
      await _withController(tester, (h) async {
        final outcome = await _successfulResult(tester, h, 'a');
        expect(h.controller.isCurrentResults(outcome), isTrue);
        final validityWhileDeleting = <bool>[];
        h.controller.addListener(() {
          if (h.controller.isDeleting('a')) {
            validityWhileDeleting.add(h.controller.isCurrentResults(outcome));
          }
        });
        final confirmation = Completer<bool?>();
        final deletion = h.controller.deleteRecording(
          _row('a'),
          confirm: (_) => confirmation.future,
        );
        expect(h.controller.isCurrentResults(outcome), isFalse);
        expect(validityWhileDeleting, isNotEmpty);
        expect(validityWhileDeleting, everyElement(isFalse));
        confirmation.complete(false);
        await deletion;
        expect(h.controller.isCurrentResults(outcome), isFalse);

        final fresh = await _successfulResult(tester, h, 'a');
        expect(h.controller.isCurrentResults(fresh), isTrue);
        expect(h.controller.isCurrentResults(outcome), isFalse);
      });
    },
  );

  testWidgets(
    'gelieferte Fehler-Outcomes werden durch markDeleted und Dispose ungueltig',
    (tester) async {
      for (final dispose in [false, true]) {
        await _withController(tester, (h) async {
          final pending = h.controller.loadResults('a');
          _openResults(h).response.completeError(
            const ApiTimeoutException('Noch aktueller Fehler'),
          );
          final outcome = (await pending)!;
          expect(h.controller.isCurrentResults(outcome), isTrue);
          if (dispose) {
            h.disposeController();
          } else {
            h.controller.markDeleted('a');
          }
          expect(h.controller.isCurrentResults(outcome), isFalse);
        });
      }
    },
  );

  testWidgets('markDeleted und Dispose verwerfen offene Erfolge wie Fehler', (
    tester,
  ) async {
    for (final dispose in [false, true]) {
      for (final fails in [false, true]) {
        await _withController(tester, (h) async {
          final pending = h.controller.loadResults('a');
          final call = _openResults(h);
          if (dispose) {
            h.disposeController();
          } else {
            h.controller.markDeleted('a');
          }
          if (fails) {
            call.response.completeError(const ApiTimeoutException('Zu spaet'));
          } else {
            call.response.complete(_snapshot('a'));
          }
          expect(await pending, isNull);
          expect(h.client.closes, 0);
          final usableClient = h.api.getRecordings();
          h.api.gets.last.complete([]);
          expect(await usableClient, isEmpty);
        });
      }
    }
  });

  testWidgets('Ergebnis-Outcome eines anderen Controllers ist nie aktuell', (
    tester,
  ) async {
    await _withController(tester, (h) async {
      final outcome = await _successfulResult(tester, h, 'a');
      final other = RecordingsController(
        api: h.api,
        analysisApi: h.analysisApi,
      );
      try {
        expect(h.controller.isCurrentResults(outcome), isTrue);
        expect(other.isCurrentResults(outcome), isFalse);
      } finally {
        other.dispose();
      }
      expect(h.controller.isCurrentResults(outcome), isTrue);
      expect(h.client.closes, 0);
    });
  });

  testWidgets(
    'Vordergrundreload und Loeschdialog einer anderen ID erhalten Ergebnis',
    (tester) async {
      await _withController(tester, (h) async {
        final outcome = await _successfulResult(tester, h, 'a');
        h.controller.invalidateLoads();
        await h.load(tester, [_row('a'), _row('b')]);
        expect(h.controller.isCurrentResults(outcome), isTrue);
        final confirmation = Completer<bool?>();
        final deletion = h.controller.deleteRecording(
          _row('b'),
          confirm: (_) => confirmation.future,
        );
        expect(h.controller.isCurrentResults(outcome), isTrue);
        confirmation.complete(false);
        await deletion;
        expect(h.controller.isCurrentResults(outcome), isTrue);
        expect(h.analysisApi.resultCalls, 1);
        expect(h.api.deletes, isEmpty);
      });
    },
  );

  testWidgets(
    'aktueller Poll fuer eine andere Analyse entwertet Ergebnis nicht',
    (tester) async {
      await _withController(tester, (h) async {
        await h.load(tester, [
          _row('a'),
          _row('b', status: 'queued', current: 'attempt-b'),
        ]);
        final outcome = await _successfulResult(tester, h, 'a');
        await tester.pump(const Duration(seconds: 2));
        await _flush(tester);
        expect(h.api.gets, hasLength(2));
        h.api.gets.last.complete([
          _row('a'),
          _row('b', status: 'done', completed: 'attempt-b'),
        ]);
        await _flush(tester);
        expect(h.controller.isAnalysisPending('b'), isFalse);
        expect(h.controller.isCurrentResults(outcome), isTrue);
        expect(h.analysisApi.resultCalls, 1);
      });
    },
  );

  testWidgets('parallele Ergebnisabrufe derselben ID bleiben beide gueltig', (
    tester,
  ) async {
    await _withController(tester, (h) async {
      final first = h.controller.loadResults('a');
      final second = h.controller.loadResults('a');
      expect(h.analysisApi.results, hasLength(2));
      h.analysisApi.results[1].response.complete(
        _snapshot('a', status: 'failed', resultsState: 'previous'),
      );
      final secondOutcome = (await second)!;
      h.analysisApi.results[0].response.complete(_snapshot('a'));
      final firstOutcome = (await first)!;
      expect(firstOutcome.results!.resultsState, AnalysisResultsState.current);
      expect(
        secondOutcome.results!.resultsState,
        AnalysisResultsState.previous,
      );
      expect(h.controller.isCurrentResults(firstOutcome), isTrue);
      expect(h.controller.isCurrentResults(secondOutcome), isTrue);
      expect(h.analysisApi.resultCalls, 2);
      expect(h.api.gets, isEmpty);
      expect(h.analysisApi.starts, 0);
    });
  });

  testWidgets(
    'bestaetigtes Loeschen einer anderen ID erhaelt offenen Ergebnisabruf',
    (tester) async {
      await _withController(tester, (h) async {
        final pending = h.controller.loadResults('a');
        final results = _openResults(h);
        final deletion = h.controller.deleteRecording(
          _row('b'),
          confirm: (_) async => true,
        );
        await _flush(tester);
        expect(h.api.deletes, hasLength(1));
        h.api.deletes.single.complete();
        final deleted = await deletion;
        expect(deleted!.shouldReload, isTrue);
        expect(h.controller.isDeleted('b'), isTrue);
        results.response.complete(_snapshot('a'));
        final outcome = (await pending)!;
        expect(h.controller.isCurrentResults(outcome), isTrue);
        expect(h.api.gets, isEmpty);
      });
    },
  );
}
