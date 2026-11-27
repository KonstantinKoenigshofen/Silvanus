// Prüft, welche JSON-Felder das Dart-Modell für Treffer, Ergebnisstand und
// Herkunft annimmt.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/models/analysis_results.dart';
import 'package:frontend/models/recording.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/api_request.dart';

// Erzeugt einen Beispieltreffer mit Art, Zeitfenster und Konfidenz.
Map<String, dynamic> _detection() => {
  'species_name': 'Turdus merula_Eurasian Blackbird',
  'start_seconds': 0,
  'end_seconds': 3.5,
  'confidence': 0.83,
};

// Erzeugt den JSON-Inhalt einer Ergebnisantwort mit wählbarem Zustand und Treffern.
Map<String, dynamic> _results({
  String state = 'current',
  List<Object?>? detections,
}) => {
  'recording_id': 'recording-a',
  'status': 'done',
  'last_successful_analysis_at': '2026-10-29T09:05:06Z',
  'results_state': state,
  'detections': detections ?? [_detection()],
};

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Verbindet den zu prüfenden API-Dienst mit dem simulierten HTTP-Client.
AnalysisApi _api(http.Client client) =>
    AnalysisApi(client: client, baseUrl: Uri.parse('http://localhost:8000'));

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

// Die JSON-Beispiele variieren Ergebniszustand, Modellangaben und Treffer.
// So wird geprüft, welche Angaben das Dart-Modell verlangt und welche fehlen dürfen.
void main() {
  late Map<String, dynamic> examples;
  setUpAll(() {
    final file = File('../fixtures/analysis_results.json');
    examples = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  });

  test('gemeinsame API-Antwort mit Treffer und null Herkunft ist lesbar', () {
    final results = AnalysisResults.fromJson(
      examples['with_detection'] as Map<String, dynamic>,
    );
    expect(results.recordingId, 'recording-123');
    expect(results.status, RecordingStatus.done);
    expect(results.resultsState, AnalysisResultsState.current);
    expect(results.lastSuccessfulAnalysisAt, DateTime.utc(2026, 10, 20, 12));
    expect(results.provenance, isNull);

    final detection = results.detections.single;
    expect(detection.speciesName, 'Erithacus rubecula_European Robin');
    expect(detection.startSeconds, 0.0);
    expect(detection.endSeconds, 3.0);
    expect(detection.confidence, 0.91);
  });

  test(
    'Ergebnisherkunft wird fuer alle drei Werte unabhaengig von Treffern gelesen',
    () {
      final states = {
        'none': AnalysisResultsState.none,
        'current': AnalysisResultsState.current,
        'previous': AnalysisResultsState.previous,
      };
      for (final entry in states.entries) {
        final results = AnalysisResults.fromJson(_results(state: entry.key));
        expect(results.resultsState, entry.value);
        expect(results.detections, hasLength(1));
      }
    },
  );

  test('erfolgreiche aktuelle Analyse ohne Treffer bleibt current', () {
    final results = AnalysisResults.fromJson(
      examples['without_detections'] as Map<String, dynamic>,
    );
    expect(results.resultsState, AnalysisResultsState.current);
    expect(results.detections, isEmpty);
    expect(results.status, RecordingStatus.done);
    expect(results.provenance?.modelId, 'test/acoustic');
    expect(results.provenance?.modelVersion, '1');
    expect(results.provenance?.confidenceThreshold, 0.2);
  });

  test(
    'Treffer bewahrt Artnamen und wandelt int sowie double in double um',
    () {
      final json = _detection()
        ..['species_name'] = '  Turdus merula_Ämsel  '
        ..['confidence'] = 1;
      final detection = AudioDetection.fromJson(json);
      expect(detection.speciesName, '  Turdus merula_Ämsel  ');
      expect(detection.startSeconds, 0.0);
      expect(detection.endSeconds, 3.5);
      expect(detection.confidence, 1.0);
      expect(detection.startSeconds, isA<double>());
      expect(detection.endSeconds, isA<double>());
      expect(detection.confidence, isA<double>());
    },
  );

  test(
    'jede numerische Treffereigenschaft ist erforderlich und muss num sein',
    () {
      for (final field in ['start_seconds', 'end_seconds', 'confidence']) {
        final missing = _detection()..remove(field);
        expect(() => AudioDetection.fromJson(missing), throwsFormatException);
        for (final invalid in <Object?>[null, '1.5', true, [], {}]) {
          final json = _detection()..[field] = invalid;
          expect(() => AudioDetection.fromJson(json), throwsFormatException);
        }
      }
    },
  );

  test(
    'NaN und beide Unendlichkeiten sind fuer alle Trefferzahlen ungueltig',
    () {
      for (final field in ['start_seconds', 'end_seconds', 'confidence']) {
        for (final invalid in [
          double.nan,
          double.infinity,
          double.negativeInfinity,
        ]) {
          final json = _detection()..[field] = invalid;
          expect(() => AudioDetection.fromJson(json), throwsFormatException);
        }
      }
    },
  );

  test('ungueltige Zeitintervalle und Konfidenzwerte werden abgelehnt', () {
    for (final invalid in [
      _detection()..['start_seconds'] = -1,
      _detection()..['start_seconds'] = 3.5,
      _detection()..['end_seconds'] = -1,
      _detection()..['confidence'] = -0.1,
      _detection()..['confidence'] = 1.1,
    ]) {
      expect(() => AudioDetection.fromJson(invalid), throwsFormatException);
    }
    final detection = AudioDetection.fromJson(_detection()..['confidence'] = 0);
    expect(detection.confidence, 0.0);
  });

  test('Artname ist als nichtleerer String erforderlich', () {
    final missing = _detection()..remove('species_name');
    expect(() => AudioDetection.fromJson(missing), throwsFormatException);
    for (final invalid in <Object?>[null, '', ' \t\n ', '\ufeff', 1, false, []]) {
      final json = _detection()..['species_name'] = invalid;
      expect(() => AudioDetection.fromJson(json), throwsFormatException);
    }
  });

  test(
    'results_state verlangt einen exakt bekannten nicht fehlenden String',
    () {
      final missing = _results()..remove('results_state');
      expect(() => AnalysisResults.fromJson(missing), throwsFormatException);
      for (final invalid in <Object?>[
        null,
        '',
        'CURRENT',
        ' current ',
        'future',
        1,
        false,
      ]) {
        final json = _results()..['results_state'] = invalid;
        expect(() => AnalysisResults.fromJson(json), throwsFormatException);
      }
    },
  );

  test(
    'detections ist eine erforderliche Liste und jeder Eintrag muss eine Map sein',
    () {
      final missing = _results()..remove('detections');
      expect(() => AnalysisResults.fromJson(missing), throwsFormatException);
      for (final invalid in <Object?>[null, {}, 'Treffer', 1, false]) {
        final json = _results()..['detections'] = invalid;
        expect(() => AnalysisResults.fromJson(json), throwsFormatException);
      }
      for (final invalidItem in <Object?>[null, 'Treffer', 1, false, []]) {
        final json = _results(detections: [invalidItem]);
        expect(() => AnalysisResults.fromJson(json), throwsFormatException);
      }
    },
  );

  test('fehlende oder explizit null gesetzte Metadaten bleiben optional', () {
    for (final explicitNull in [false, true]) {
      final json = _results(detections: []);
      for (final field in [
        'recording_id',
        'status',
        'last_successful_analysis_at',
      ]) {
        if (explicitNull) {
          json[field] = null;
        } else {
          json.remove(field);
        }
      }
      final results = AnalysisResults.fromJson(json);
      expect(results.recordingId, isNull);
      expect(results.status, RecordingStatus.unknown);
      expect(results.rawStatus, isNull);
      expect(results.lastSuccessfulAnalysisAt, isNull);
    }
  });

  test('alle bekannten Aufnahmestatus werden mit ihrem Rohwert gelesen', () {
    final statuses = {
      'uploaded': RecordingStatus.uploaded,
      'queued': RecordingStatus.queued,
      'processing': RecordingStatus.processing,
      'done': RecordingStatus.done,
      'failed': RecordingStatus.failed,
    };
    for (final entry in statuses.entries) {
      final json = _results()..['status'] = entry.key;
      final results = AnalysisResults.fromJson(json);
      expect(results.status, entry.value);
      expect(results.rawStatus, entry.key);
    }
  });

  test(
    'unbekannter Aufnahmestatus bleibt mit unveraendertem Rohwert erhalten',
    () {
      final json = _results()
        ..['status'] = '  future-status  '
        ..['recording_id'] = '  Bereich / 01  ';
      final results = AnalysisResults.fromJson(json);
      expect(results.status, RecordingStatus.unknown);
      expect(results.rawStatus, '  future-status  ');
      expect(results.recordingId, '  Bereich / 01  ');
    },
  );

  test(
    'optionale Metadaten lehnen falsche Typen und vorhandene leere ID ab',
    () {
      for (final field in [
        'recording_id',
        'status',
        'last_successful_analysis_at',
      ]) {
        for (final invalid in <Object>[1, false, [], {}]) {
          final json = _results()..[field] = invalid;
          expect(() => AnalysisResults.fromJson(json), throwsFormatException);
        }
      }
      for (final invalid in ['', ' \n\t ']) {
        final json = _results()..['recording_id'] = invalid;
        expect(() => AnalysisResults.fromJson(json), throwsFormatException);
      }
    },
  );

  test(
    'Zeitstempel werden geparst und nicht lesbare Angaben werden abgewiesen',
    () {
      final json = _results()
        ..['last_successful_analysis_at'] = '2026-10-29T11:05:06+02:00';
      final results = AnalysisResults.fromJson(json);
      expect(
        results.lastSuccessfulAnalysisAt,
        DateTime.utc(2026, 10, 29, 9, 5, 6),
      );
      for (final invalid in ['', 'kein Datum']) {
        final invalidJson = _results()
          ..['last_successful_analysis_at'] = invalid;
        expect(
          () => AnalysisResults.fromJson(invalidJson),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'Trefferliste ist eine unveraenderliche Kopie der JSON-Ausgangsdaten',
    () {
      final jsonDetection = _detection();
      final jsonList = [jsonDetection];
      final results = AnalysisResults.fromJson(_results(detections: jsonList));
      jsonDetection['species_name'] = 'spaeter geaendert';
      jsonList.clear();
      expect(results.detections, hasLength(1));
      expect(
        results.detections.single.speciesName,
        'Turdus merula_Eurasian Blackbird',
      );
      expect(() => results.detections.clear(), throwsUnsupportedError);
      expect(
        () => results.detections.add(AudioDetection.fromJson(_detection())),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'API sendet GET an kodierte Aufnahme-ID und liefert typisierte Backenddaten',
    () async {
      http.Request? captured;
      var calls = 0;
      final client = MockClient((request) async {
        captured = request;
        calls++;
        return _json(_results()..['recording_id'] = 'backend-id');
      });
      addTearDown(client.close);

      final AnalysisResults results = await _api(
        client,
      ).getDetections('wald / A');
      expect(calls, 1);
      expect(captured!.method, 'GET');
      expect(
        captured!.url.toString(),
        'http://localhost:8000/recordings/wald%20%2F%20A/detections',
      );
      expect(results.recordingId, 'backend-id');
      expect(results.resultsState, AnalysisResultsState.current);
      expect(results.status, RecordingStatus.done);
      expect(
        results.detections.single.speciesName,
        'Turdus merula_Eurasian Blackbird',
      );
      expect(results.detections.single.startSeconds, 0.0);
      expect(
        results.lastSuccessfulAnalysisAt,
        DateTime.utc(2026, 10, 29, 9, 5, 6),
      );
    },
  );

  test(
    'API ergaenzt fehlende recording_id nicht aus dem angefragten Pfad',
    () async {
      final client = MockClient(
        (_) async => _json({'results_state': 'none', 'detections': []}),
      );
      addTearDown(client.close);

      final AnalysisResults results = await _api(
        client,
      ).getDetections('request-id');
      expect(results.recordingId, isNull);
      expect(results.rawStatus, isNull);
      expect(results.status, RecordingStatus.unknown);
      expect(results.lastSuccessfulAnalysisAt, isNull);
    },
  );

  test(
    'HTTP 404 bleibt eine AnalysisApiException mit Backendmeldung',
    () async {
      final client = MockClient(
        (_) async => _json({'detail': 'Aufnahme nicht gefunden'}, 404),
      );
      addTearDown(client.close);
      await expectLater(
        _api(client).getDetections('a'),
        throwsA(
          isA<AnalysisApiException>()
              .having((error) => error.statusCode, 'statusCode', 404)
              .having(
                (error) => error.message,
                'message',
                'Aufnahme nicht gefunden',
              ),
        ),
      );
    },
  );

  test(
    'HTTP 503 mit ungueltigem JSON behaelt die bestehende Fallbackmeldung',
    () async {
      final client = MockClient(
        (_) async => http.Response('Service Unavailable', 503),
      );
      addTearDown(client.close);
      await expectLater(
        _api(client).getDetections('a'),
        throwsA(
          isA<AnalysisApiException>()
              .having((error) => error.statusCode, 'statusCode', 503)
              .having(
                (error) => error.message,
                'message',
                'Analyseergebnisse konnten nicht geladen werden (HTTP 503)',
              ),
        ),
      );
    },
  );

  test(
    'HTTP 200 mit kaputtem JSON oder falscher aeusserer Form wirft FormatException',
    () async {
      var body = '';
      final client = MockClient((_) async => http.Response(body, 200));
      addTearDown(client.close);
      final api = _api(client);
      for (final invalid in [
        'kein JSON',
        '{',
        'null',
        '[]',
        '1',
        'true',
        '"Text"',
      ]) {
        body = invalid;
        await expectLater(api.getDetections('a'), throwsFormatException);
      }
    },
  );

  test(
    'API validiert auch Modellpflichtfelder und verschachtelte Treffer einmalig an der Grenze',
    () async {
      var body = <String, dynamic>{};
      final client = MockClient((_) async => _json(body));
      addTearDown(client.close);
      final api = _api(client);
      for (final invalid in <Map<String, dynamic>>[
        {},
        _results()..['results_state'] = 'future',
        _results()..['detections'] = null,
        _results(detections: [_detection()..['confidence'] = '0.8']),
        _results(detections: [_detection()..remove('species_name')]),
        _results()..['status'] = 1,
      ]) {
        body = invalid;
        await expectLater(api.getDetections('a'), throwsFormatException);
      }
    },
  );

  testWidgets(
    'API behaelt das Zehn-Sekunden-Zeitlimit ohne automatischen Retry',
    (tester) async {
      final response = Completer<http.Response>();
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return response.future;
      });
      Object? failure;
      var succeeded = false;
      final handled = _api(client)
          .getDetections('a')
          .then<void>(
            (_) => succeeded = true,
            onError: (Object error, StackTrace stack) {
              failure = error;
            },
          );
      try {
        await _flush(tester);
        expect(calls, 1);
        await tester.pump(const Duration(seconds: 9));
        await _flush(tester);
        expect(failure, isNull);
        expect(succeeded, isFalse);
        await tester.pump(const Duration(seconds: 1));
        await _flush(tester);
        expect(
          failure,
          isA<ApiTimeoutException>().having(
            (error) => error.message,
            'message',
            'Zeitüberschreitung beim Laden der Analyseergebnisse. '
                'Bitte versuche es erneut.',
          ),
        );
        expect(calls, 1);
        expect(succeeded, isFalse);
      } finally {
        if (!response.isCompleted) response.complete(_json(_results()));
        await _flush(tester);
        await handled;
        client.close();
      }
    },
  );
}
