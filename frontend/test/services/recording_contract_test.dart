// Prüft, welche Aufnahme- und Uploadfelder das Frontend aus den
// Backend-Antworten übernimmt.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/services/recordings_api.dart';

// Absichtlich ohne charset: Die JSON-Bytes müssen als UTF-8 gelesen werden.
http.Response _json(Object? data, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(data)),
  status,
  headers: {'content-type': 'application/json'},
);

// Spielt einen Listenabruf mit vorgegebener HTTP-Antwort durch und gibt die gelesenen Daten
// zurück.
Future<List<dynamic>> _getResponse(http.Response response) async {
  var requests = 0;
  final client = MockClient((request) async {
    requests++;
    expect(request.method, 'GET');
    expect(request.url.path, '/recordings');
    return response;
  });
  try {
    final recordings = await RecordingsApi(client: client).getRecordings();
    expect(requests, 1);
    return recordings;
  } finally {
    client.close();
  }
}

// Lässt den Aufnahmedienst die vorgegebenen Beispieldaten als Listenantwort einlesen.
Future<List<dynamic>> _get(Object? data) => _getResponse(_json(data));

// Spielt einen Datei-Upload mit der vorgegebenen HTTP-Rückmeldung durch.
Future<dynamic> _uploadResponse(http.Response response) async {
  var requests = 0;
  final client = MockClient((request) async {
    requests++;
    expect(request.method, 'POST');
    expect(request.url.path, '/recordings');
    expect(request.headers['content-type'], startsWith('multipart/form-data'));
    expect(request.body, contains('name="file"'));
    expect(request.body, contains('filename="forest.wav"'));
    return response;
  });
  try {
    final result = await RecordingsApi(client: client).uploadRecording(
      filename: 'forest.wav',
      bytes: utf8.encode('TEST_AUDIO_CONTENT'),
    );
    expect(requests, 1);
    return result;
  } finally {
    client.close();
  }
}

// Lässt den Uploadcode die vorgegebenen Daten als erfolgreiche Serverantwort einlesen.
Future<dynamic> _upload(Object? data) => _uploadResponse(_json(data, 201));

// Prüft den Enum-Typ und liest seinen Namen für den Vergleich im Test.
String _enumName(Object? value) {
  expect(value, isA<Enum>());
  return (value as Enum).name;
}

// Die Listenansicht und die Uploadbestätigung erhalten unterschiedliche
// JSON-Formate. Für jedes wird getrennt geprüft, welche Felder erforderlich sind.
void main() {
  test(
    'liest alle sieben Aufnahmefelder und UTF-8-Dateinamen als typisierte Werte',
    () async {
      final recordings = await _get([
        {
          'id': 'recording-1',
          'filename': 'Ufer-Vögel.wav',
          'status': 'queued',
          'uploaded_at': '2026-10-27T08:10:00+02:00',
          'analysis_queued_at': '2026-10-27T08:11:00+02:00',
          'current_analysis_attempt_id': 'new-attempt',
          'last_completed_analysis_attempt_id': 'old-attempt',
        },
      ]);

      expect(recordings, hasLength(1));
      expect(recordings.single, isNot(isA<Map>()));
      final dynamic recording = recordings.single;
      expect(recording.id, 'recording-1');
      expect(recording.filename, 'Ufer-Vögel.wav');
      expect(_enumName(recording.status), 'queued');
      expect(recording.rawStatus, 'queued');
      expect(recording.uploadedAt, DateTime.utc(2026, 10, 27, 6, 10));
      expect(recording.analysisQueuedAt, DateTime.utc(2026, 10, 27, 6, 11));
      expect(recording.currentAnalysisAttemptId, 'new-attempt');
      expect(recording.lastCompletedAnalysisAttemptId, 'old-attempt');
    },
  );

  test('erkennt alle fünf bekannten Aufnahmestatus', () async {
    const statuses = ['uploaded', 'queued', 'processing', 'done', 'failed'];
    final recordings = await _get([
      for (final status in statuses) {'id': status, 'status': status},
    ]);

    expect(recordings, hasLength(statuses.length));
    for (var index = 0; index < statuses.length; index++) {
      expect(recordings[index], isNot(isA<Map>()));
      final dynamic recording = recordings[index];
      expect(recording.id, statuses[index]);
      expect(_enumName(recording.status), statuses[index]);
      expect(recording.rawStatus, statuses[index]);
    }
  });

  test(
    'erlaubt minimale Aufnahmen und explizit leere optionale Felder',
    () async {
      final recordings = await _get([
        {'id': 'minimal'},
        {
          'id': 'nullable',
          'filename': null,
          'status': null,
          'uploaded_at': null,
          'analysis_queued_at': null,
          'current_analysis_attempt_id': null,
          'last_completed_analysis_attempt_id': null,
        },
      ]);

      expect(recordings, hasLength(2));
      for (final item in recordings) {
        expect(item, isNot(isA<Map>()));
        final dynamic recording = item;
        expect(recording.id, isIn(['minimal', 'nullable']));
        expect(recording.filename, isNull);
        expect(_enumName(recording.status), 'unknown');
        expect(recording.rawStatus, isNull);
        expect(recording.uploadedAt, isNull);
        expect(recording.analysisQueuedAt, isNull);
        expect(recording.currentAnalysisAttemptId, isNull);
        expect(recording.lastCompletedAnalysisAttemptId, isNull);
      }
    },
  );

  test(
    'bewahrt unbekannte Aufnahmestatus ohne sie als bekannt auszugeben',
    () async {
      final recordings = await _get([
        {'id': 'future', 'status': 'archived_by_future_backend'},
      ]);

      expect(recordings.single, isNot(isA<Map>()));
      final dynamic recording = recordings.single;
      expect(_enumName(recording.status), 'unknown');
      expect(recording.rawStatus, 'archived_by_future_backend');
    },
  );

  test(
    'weist fehlende, leere und falsch typisierte Aufnahme-IDs zurück',
    () async {
      final invalidRows = <Map<String, Object?>>[
        {},
        {'id': null},
        {'id': ''},
        {'id': '   '},
        {'id': 123},
      ];
      for (final row in invalidRows) {
        await expectLater(
          _get([row]),
          throwsA(isA<FormatException>()),
          reason: 'Ungültige Aufnahme-ID in $row',
        );
      }
    },
  );

  test('weist unlesbare Zeitangaben in beiden Datumsfeldern zurück', () async {
    for (final field in ['uploaded_at', 'analysis_queued_at']) {
      for (final value in ['', 'kein Datum', '2026-10-27Tkeine-Uhrzeit']) {
        await expectLater(
          _get([
            {'id': 'invalid-date', field: value},
          ]),
          throwsA(isA<FormatException>()),
          reason: 'Ungültiges Datum für $field: $value',
        );
      }
    }
  });

  test('weist falsche Typen optionaler Aufnahmefelder zurück', () async {
    final invalidFields = <Map<String, Object?>>[
      {'filename': 42},
      {'status': false},
      {'uploaded_at': 123},
      {'analysis_queued_at': []},
      {'current_analysis_attempt_id': 17},
      {'last_completed_analysis_attempt_id': {}},
    ];
    for (final fields in invalidFields) {
      await expectLater(
        _get([
          {'id': 'invalid-field', ...fields},
        ]),
        throwsA(isA<FormatException>()),
        reason: 'Falscher Aufnahmefeldtyp in $fields',
      );
    }
  });

  test('verlangt für den Listenendpunkt ein JSON-Array', () async {
    for (final body in [null, {}, 'keine Liste', 42]) {
      await expectLater(
        _get(body),
        throwsA(isA<FormatException>()),
        reason: 'Ungültige Listenform: $body',
      );
    }
  });

  test('verlangt für jeden Listeneintrag ein JSON-Objekt', () async {
    for (final item in [null, 'keine Aufnahme', 42, []]) {
      await expectLater(
        _get([
          {'id': 'valid'},
          item,
        ]),
        throwsA(isA<FormatException>()),
        reason: 'Ungültiger Listeneintrag: $item',
      );
    }
  });

  test(
    'meldet ungültiges JSON an beiden Parsergrenzen als FormatException',
    () async {
      // Erzeugt eine fehlerhafte JSON-Antwort mit dem zu prüfenden HTTP-Status.
      http.Response invalidJson(int status) => http.Response.bytes(
        utf8.encode('{ kein gültiges JSON'),
        status,
        headers: {'content-type': 'application/json'},
      );

      await expectLater(
        _getResponse(invalidJson(200)),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        _uploadResponse(invalidJson(201)),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'liest einen eingereihten Upload als separates Ergebnis mit derselben Statusart',
    () async {
      // Die 201-Antwort enthält weder Dateinamen noch Zeitstempel.
      final result = await _upload({
        'id': 'uploaded-recording',
        'status': 'uploaded',
        'analysis_status': 'queued',
        'analysis_attempt_id': 'upload-attempt',
        'analysis_error': null,
      });

      expect(result, isNot(isA<Map>()));
      final dynamic upload = result;
      expect(upload.id, 'uploaded-recording');
      expect(_enumName(upload.status), 'uploaded');
      expect(upload.rawStatus, 'uploaded');
      expect(_enumName(upload.analysisStatus), 'queued');
      expect(upload.rawAnalysisStatus, 'queued');
      expect(upload.analysisAttemptId, 'upload-attempt');
      expect(upload.analysisError, isNull);

      final recordings = await _get([
        {'id': 'existing', 'status': 'uploaded'},
      ]);
      expect(recordings.single, isNot(isA<Map>()));
      final dynamic recording = recordings.single;
      expect(upload.status, recording.status);
      expect(upload.runtimeType, isNot(recording.runtimeType));
    },
  );

  test(
    'liest einen gespeicherten Upload mit Queuefehler und UTF-8-Fehlertext',
    () async {
      final result = await _upload({
        'id': 'stored-recording',
        'status': 'uploaded',
        'analysis_status': 'not_queued',
        'analysis_attempt_id': null,
        'analysis_error':
            'Die Warteschlange ist vorübergehend nicht verfügbar.',
      });

      expect(result, isNot(isA<Map>()));
      final dynamic upload = result;
      expect(upload.id, 'stored-recording');
      expect(_enumName(upload.status), 'uploaded');
      expect(_enumName(upload.analysisStatus), 'notQueued');
      expect(upload.rawAnalysisStatus, 'not_queued');
      expect(upload.analysisAttemptId, isNull);
      expect(
        upload.analysisError,
        'Die Warteschlange ist vorübergehend nicht verfügbar.',
      );
    },
  );

  test('erlaubt alte Uploadantworten ohne optionale Analysefelder', () async {
    for (final body in [
      {'id': 'minimal-upload'},
      {
        'id': 'nullable-upload',
        'status': 'uploaded',
        'analysis_status': null,
        'analysis_attempt_id': null,
        'analysis_error': null,
      },
    ]) {
      final result = await _upload(body);
      expect(result, isNot(isA<Map>()));
      final dynamic upload = result;
      expect(upload.id, body['id']);
      expect(
        _enumName(upload.status),
        body.containsKey('status') ? 'uploaded' : 'unknown',
      );
      expect(upload.rawStatus, body['status']);
      expect(_enumName(upload.analysisStatus), 'unknown');
      expect(upload.rawAnalysisStatus, isNull);
      expect(upload.analysisAttemptId, isNull);
      expect(upload.analysisError, isNull);
    }
  });

  test(
    'bewahrt unbekannte Aufnahme- und Analysestatus einer Uploadantwort',
    () async {
      final result = await _upload({
        'id': 'future-upload',
        'status': 'stored_elsewhere',
        'analysis_status': 'waiting_for_external_worker',
      });

      expect(result, isNot(isA<Map>()));
      final dynamic upload = result;
      expect(_enumName(upload.status), 'unknown');
      expect(upload.rawStatus, 'stored_elsewhere');
      expect(_enumName(upload.analysisStatus), 'unknown');
      expect(upload.rawAnalysisStatus, 'waiting_for_external_worker');
      expect(upload.analysisAttemptId, isNull);
      expect(upload.analysisError, isNull);
    },
  );

  test('verlangt für die Uploadantwort ein JSON-Objekt', () async {
    for (final body in [null, [], 'kein Uploadergebnis', 42]) {
      await expectLater(
        _upload(body),
        throwsA(isA<FormatException>()),
        reason: 'Ungültige Uploadform: $body',
      );
    }
  });

  test(
    'weist fehlende, leere und falsch typisierte Upload-IDs zurück',
    () async {
      final invalidResults = <Map<String, Object?>>[
        {},
        {'id': null},
        {'id': ''},
        {'id': '   '},
        {'id': 123},
      ];
      for (final result in invalidResults) {
        await expectLater(
          _upload(result),
          throwsA(isA<FormatException>()),
          reason: 'Ungültige Upload-ID in $result',
        );
      }
    },
  );

  test(
    'weist falsch typisierte Status- und Analysefelder der Uploadantwort zurück',
    () async {
      final invalidFields = <Map<String, Object?>>[
        {'status': 42},
        {'analysis_status': false},
        {'analysis_attempt_id': 123},
        {'analysis_error': []},
      ];
      for (final fields in invalidFields) {
        await expectLater(
          _upload({'id': 'invalid-upload-field', ...fields}),
          throwsA(isA<FormatException>()),
          reason: 'Falscher Uploadfeldtyp in $fields',
        );
      }
    },
  );
}
