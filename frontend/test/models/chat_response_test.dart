// Prüft das Einlesen und Validieren von Chatantworten und ihren verschiedenen
// Quellentypen.

import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/analysis_results.dart';
import 'package:frontend/models/chat_response.dart';
import 'package:frontend/models/recording.dart';

// Erzeugt JSON-Beispieldaten für eine zitierte Seite der Aufnahmenliste.
Map<String, dynamic> _listSource() => {
  'source_id': 'S1',
  'kind': 'recording_list',
  'data': <String, dynamic>{
    'total': 7,
    'limit': 2,
    'offset': 1,
    'returned_count': 2,
    'has_more': true,
  },
};

// Erzeugt eine Beispielquelle mit den Metadaten einer einzelnen Aufnahme.
Map<String, dynamic> _recordingSource({bool counts = true}) => {
  'source_id': 'S2',
  'kind': 'recording',
  'data': <String, dynamic>{
    'recording_id': ' recording-ä ',
    'filename': '  Bach – Frühjahr.wav  ',
    'status': 'failed',
    'uploaded_at': '2026-11-02T10:00:00+01:00',
    'last_successful_analysis_at': '2026-11-02T09:05:00Z',
    'results_state': 'previous',
    if (counts) ...{
      'total_detections': 12,
      'matching_detections': 3,
      'min_confidence': 0.75,
    },
  },
};

// Erzeugt eine Beispielquelle für einen einzelnen BirdNET-Treffer.
Map<String, dynamic> _detectionSource() => {
  'source_id': 'S3',
  'kind': 'detection',
  'data': <String, dynamic>{
    'recording_id': 'recording-ä',
    'filename': 'Bach – Frühjahr.wav',
    'species_name': 'Turdus merula_Common Blackbird',
    'confidence': 0.91,
    'start_seconds': 6,
    'end_seconds': 9.5,
    'last_successful_analysis_at': '2026-11-02T09:05:00Z',
    'results_state': 'current',
  },
};

// Bündelt die vorgegebenen Quellen in einer simulierten Chatantwort.
Map<String, dynamic> _response({List<dynamic>? sources}) => {
  'answer': '  BirdNET liefert einen Modellhinweis auf eine Amsel.\n',
  'sources': sources ?? [_listSource(), _recordingSource(), _detectionSource()],
};

// Greift auf die Nutzdaten einer Beispielquelle für gezielte Änderungen im Test zu.
Map<String, dynamic> _data(Map<String, dynamic> source) =>
    source['data'] as Map<String, dynamic>;

// Die Beispieldaten entsprechen dem JSON von POST /chat. Die Tests verfolgen
// für jede Quellenart, welche Felder nach dem Einlesen in Dart zur Verfügung stehen.
void main() {
  test('liest Antwort und Quellen in der gelieferten Reihenfolge', () {
    final response = ChatResponse.fromJson(_response());

    expect(
      response.answer,
      '  BirdNET liefert einen Modellhinweis auf eine Amsel.\n',
    );
    expect(response.sources.map((source) => source.sourceId), [
      'S1',
      'S2',
      'S3',
    ]);
    expect(response.sources.map((source) => source.kind), [
      ChatSourceKind.recordingList,
      ChatSourceKind.recording,
      ChatSourceKind.detection,
    ]);
  });

  test('liest die Seitenangaben einer Übersichtsquelle typisiert', () {
    final response = ChatResponse.fromJson(_response(sources: [_listSource()]));
    final source = response.sources.single as ChatRecordingListSource;

    expect(source.total, 7);
    expect(source.limit, 2);
    expect(source.offset, 1);
    expect(source.returnedCount, 2);
    expect(source.hasMore, isTrue);
  });

  test('liest Metadaten und Filterzählungen einer Aufnahmequelle', () {
    final response = ChatResponse.fromJson(
      _response(sources: [_recordingSource()]),
    );
    final source = response.sources.single as ChatRecordingSource;

    expect(source.recordingId, ' recording-ä ');
    expect(source.filename, '  Bach – Frühjahr.wav  ');
    expect(source.rawStatus, 'failed');
    expect(source.status, RecordingStatus.failed);
    expect(source.uploadedAt, DateTime.utc(2026, 11, 2, 9));
    expect(source.lastSuccessfulAnalysisAt, DateTime.utc(2026, 11, 2, 9, 5));
    expect(source.resultsState, AnalysisResultsState.previous);
    expect(source.detectionCounts!.totalDetections, 12);
    expect(source.detectionCounts!.matchingDetections, 3);
    expect(source.detectionCounts!.minConfidence, 0.75);
  });

  test('liest einen Modellhinweis mit Zeitsegment und Konfidenz', () {
    final response = ChatResponse.fromJson(
      _response(sources: [_detectionSource()]),
    );
    final source = response.sources.single as ChatDetectionSource;

    expect(source.recordingId, 'recording-ä');
    expect(source.filename, 'Bach – Frühjahr.wav');
    expect(source.speciesName, 'Turdus merula_Common Blackbird');
    expect(source.confidence, 0.91);
    expect(source.startSeconds, 6.0);
    expect(source.endSeconds, 9.5);
    expect(source.lastSuccessfulAnalysisAt, DateTime.utc(2026, 11, 2, 9, 5));
    expect(source.resultsState, AnalysisResultsState.current);
  });

  test('erlaubt eine erklärende Antwort ohne gelieferte Quellen', () {
    final response = ChatResponse.fromJson(_response(sources: []));
    expect(response.sources, isEmpty);
  });

  test('zählt die Antwortgrenze wie das Backend in Unicode-Codepoints', () {
    final json = _response(sources: [])..['answer'] = '🌳' * 12000;
    expect(ChatResponse.fromJson(json).answer.runes.length, 12000);
  });

  test('Quellenliste und typisierte Werte bleiben unabhängige Snapshots', () {
    final raw = _response();
    final response = ChatResponse.fromJson(raw);
    final rawSources = raw['sources'] as List<dynamic>;
    _data(rawSources[0] as Map<String, dynamic>)['total'] = 999;
    _data(rawSources[1] as Map<String, dynamic>)['filename'] = 'verändert.wav';
    _data(rawSources[1] as Map<String, dynamic>)['matching_detections'] = 999;
    _data(rawSources[2] as Map<String, dynamic>)['confidence'] = 0;
    rawSources.clear();

    expect(response.sources.length, 3);
    expect((response.sources[0] as ChatRecordingListSource).total, 7);
    final recording = response.sources[1] as ChatRecordingSource;
    expect(recording.filename, '  Bach – Frühjahr.wav  ');
    expect(recording.detectionCounts!.matchingDetections, 3);
    expect((response.sources[2] as ChatDetectionSource).confidence, 0.91);
    expect(() => response.sources.clear(), throwsUnsupportedError);
  });

  test(
    'erlaubt Aufnahmequellen ohne erfolgreichen Stand und ohne Zählungen',
    () {
      final source = _recordingSource(counts: false);
      _data(source)
        ..['status'] = 'uploaded'
        ..['last_successful_analysis_at'] = null
        ..['results_state'] = 'none';
      final parsed =
          ChatResponse.fromJson(_response(sources: [source])).sources.single
              as ChatRecordingSource;

      expect(parsed.lastSuccessfulAnalysisAt, isNull);
      expect(parsed.detectionCounts, isNull);
      expect(parsed.resultsState, AnalysisResultsState.none);
    },
  );

  test('erlaubt erfolgreiche Nulltreffer und numerische Konfidenzgrenzen', () {
    final source = _recordingSource();
    _data(source)
      ..['status'] = 'done'
      ..['results_state'] = 'current'
      ..['total_detections'] = 0
      ..['matching_detections'] = 0
      ..['min_confidence'] = 1;
    final parsed =
        ChatResponse.fromJson(_response(sources: [source])).sources.single
            as ChatRecordingSource;

    expect(parsed.detectionCounts!.totalDetections, 0);
    expect(parsed.detectionCounts!.matchingDetections, 0);
    expect(parsed.detectionCounts!.minConfidence, 1.0);
  });

  test('behält zukünftige Aufnahmestatus als rawStatus bei', () {
    final source = _recordingSource();
    _data(source)['status'] = 'archived';
    final parsed =
        ChatResponse.fromJson(_response(sources: [source])).sources.single
            as ChatRecordingSource;

    expect(parsed.status, RecordingStatus.unknown);
    expect(parsed.rawStatus, 'archived');
  });

  test('zusätzliche JSON-Felder beeinträchtigen bekannte Quelldaten nicht', () {
    final source = _detectionSource()..['future_source_field'] = true;
    _data(source)['future_data_field'] = {
      'nested': ['new'],
    };
    final raw = _response(sources: [source])..['future_response_field'] = 123;
    final parsed = ChatResponse.fromJson(raw).sources.single;

    expect(parsed, isA<ChatDetectionSource>());
    expect(parsed.sourceId, 'S3');
  });

  test('weist doppelte Quellenkennungen zurück', () {
    final duplicate = _detectionSource()..['source_id'] = 'S1';
    expect(
      () =>
          ChatResponse.fromJson(_response(sources: [_listSource(), duplicate])),
      throwsFormatException,
    );
  });

  final invalidResponses = <String, Map<String, dynamic>>{
    'fehlende Antwort': _response()..remove('answer'),
    'leere Antwort': _response()..['answer'] = '',
    'reine Leerzeichen': _response()..['answer'] = ' \n\t',
    'Antwort als Zahl': _response()..['answer'] = 17,
    'zu lange Antwort': _response()..['answer'] = '🌳' * 12001,
    'fehlende Quellenliste': _response()..remove('sources'),
    'Quellen als Objekt': _response()..['sources'] = <String, dynamic>{},
    'ungültiger Listeneintrag': _response(sources: ['S1']),
  };
  for (final entry in invalidResponses.entries) {
    test('weist ungültige Antwort zurück: ${entry.key}', () {
      expect(() => ChatResponse.fromJson(entry.value), throwsFormatException);
    });
  }

  test('weist unbekannte Quellenarten und ungültige Quellobjekte zurück', () {
    for (final source in [
      _listSource()..['kind'] = 'satellite',
      _listSource()..['source_id'] = ' \n',
      _listSource()..['source_id'] = 1,
      _listSource()..['data'] = [],
    ]) {
      expect(
        () => ChatResponse.fromJson(_response(sources: [source])),
        throwsFormatException,
      );
    }
  });

  test(
    'Seitenangaben benötigen passende primitive Typen und gültige Grenzen',
    () {
      for (final change in <Map<String, dynamic>>[
        {'total': -1},
        {'total': 1.0},
        {'limit': 0},
        {'limit': 101},
        {'offset': -1},
        {'returned_count': true},
        {'has_more': 'true'},
      ]) {
        final source = _listSource();
        _data(source).addAll(change);
        expect(
          () => ChatResponse.fromJson(_response(sources: [source])),
          throwsFormatException,
        );
      }
    },
  );

  test('nullable Erfolgszeitpunkt muss als Feld vorhanden sein', () {
    final source = _recordingSource();
    _data(source).remove('last_successful_analysis_at');
    expect(
      () => ChatResponse.fromJson(_response(sources: [source])),
      throwsFormatException,
    );
  });

  test('weist unlesbare und falsch typisierte Zeitpunkte zurück', () {
    for (final change in <Map<String, dynamic>>[
      {'uploaded_at': 'kein Datum'},
      {'uploaded_at': 123},
      {'last_successful_analysis_at': 'kein Datum'},
    ]) {
      final source = _recordingSource();
      _data(source).addAll(change);
      expect(
        () => ChatResponse.fromJson(_response(sources: [source])),
        throwsFormatException,
      );
    }
    final detection = _detectionSource();
    _data(detection)['last_successful_analysis_at'] = null;
    expect(
      () => ChatResponse.fromJson(_response(sources: [detection])),
      throwsFormatException,
    );
  });

  test(
    'optionale Filterzählungen sind entweder vollständig oder fehlen ganz',
    () {
      for (final field in [
        'total_detections',
        'matching_detections',
        'min_confidence',
      ]) {
        final source = _recordingSource();
        _data(source).remove(field);
        expect(
          () => ChatResponse.fromJson(_response(sources: [source])),
          throwsFormatException,
        );
      }
    },
  );

  test('Zählungen und Konfidenzfilter benötigen gültige Zahlen', () {
    for (final change in <Map<String, dynamic>>[
      {'total_detections': -1},
      {'matching_detections': 1.0},
      {'min_confidence': -0.1},
      {'min_confidence': 1.1},
      {'min_confidence': double.nan},
    ]) {
      final source = _recordingSource();
      _data(source).addAll(change);
      expect(
        () => ChatResponse.fromJson(_response(sources: [source])),
        throwsFormatException,
      );
    }
  });

  test(
    'Ergebniszustände müssen bekannt sein und Treffer können nicht none sein',
    () {
      for (final source in [
        _recordingSource()
          ..['data'] = {
            ..._data(_recordingSource()),
            'results_state': 'unknown',
          },
        _detectionSource()
          ..['data'] = {..._data(_detectionSource()), 'results_state': 'none'},
      ]) {
        expect(
          () => ChatResponse.fromJson(_response(sources: [source])),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'Treffer benötigen endliche Zahlen und Konfidenzen zwischen null und eins',
    () {
      for (final change in <Map<String, dynamic>>[
        {'start_seconds': double.infinity},
        {'end_seconds': '9.5'},
        {'confidence': double.nan},
        {'confidence': -0.1},
        {'confidence': 1.1},
      ]) {
        final source = _detectionSource();
        _data(source).addAll(change);
        expect(
          () => ChatResponse.fromJson(_response(sources: [source])),
          throwsFormatException,
        );
      }
    },
  );

  test('Pflichttexte in den Quelldaten dürfen nicht fehlen oder leer sein', () {
    for (final change in <Map<String, dynamic>>[
      {'recording_id': ''},
      {'filename': ' \n'},
      {'species_name': null},
    ]) {
      final source = _detectionSource();
      _data(source).addAll(change);
      expect(
        () => ChatResponse.fromJson(_response(sources: [source])),
        throwsFormatException,
      );
    }
  });
}
