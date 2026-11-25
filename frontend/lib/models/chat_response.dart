import 'analysis_results.dart';
import 'recording.dart';

enum ChatSourceKind { recordingList, recording, detection }

/// Antwort und Quellensnapshots genau eines POST-/chat-Aufrufs.
class ChatResponse {
  final String answer;
  final String? comparisonNote;
  final List<ChatSource> sources;

  const ChatResponse._({
    required this.answer,
    required this.sources,
    this.comparisonNote,
  });

  factory ChatResponse.fromJson(Map<String, dynamic> json) {
    final answer = _text(json, 'answer', maxLength: 12000);
    final rawSources = json['sources'];
    if (rawSources is! List) {
      throw const FormatException(
        'Für die Chat-Quellen wird eine Liste erwartet.',
      );
    }
    final ids = <String>{};
    final sources = <ChatSource>[];
    for (final item in rawSources) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException(
          'Eine Chat-Quelle muss ein JSON-Objekt sein.',
        );
      }
      final source = ChatSource.fromJson(item);
      if (!ids.add(source.sourceId)) {
        throw const FormatException(
          'Die Chat-Antwort enthält doppelte Quellenkennungen.',
        );
      }
      sources.add(source);
    }
    return ChatResponse._(
      answer: answer,
      comparisonNote: json['comparison_note'] == null
          ? null
          : _text(json, 'comparison_note'),
      sources: List<ChatSource>.unmodifiable(sources),
    );
  }
}

/// Typisierte Daten; die ursprüngliche veränderliche JSON-Map wird nicht behalten.
sealed class ChatSource {
  final String sourceId;

  const ChatSource._(this.sourceId);

  ChatSourceKind get kind;

  // Der Wert kind aus der Python-API bestimmt, welche Felder zur Quelle gehören.
  // Ein einzelner Treffer enthält zum Beispiel das Zeitfenster innerhalb der WAV.
  factory ChatSource.fromJson(Map<String, dynamic> json) {
    final sourceId = _text(json, 'source_id', maxLength: 200);
    final data = json['data'];
    if (data is! Map<String, dynamic>) {
      throw const FormatException(
        'Die Quelldaten müssen ein JSON-Objekt sein.',
      );
    }
    return switch (json['kind']) {
      'recording_list' => ChatRecordingListSource._(
        sourceId: sourceId,
        total: _count(data, 'total'),
        limit: _count(data, 'limit', minimum: 1, maximum: 100),
        offset: _count(data, 'offset'),
        returnedCount: _count(data, 'returned_count'),
        hasMore: _boolean(data, 'has_more'),
      ),
      'recording' => ChatRecordingSource._(
        sourceId: sourceId,
        recordingId: _text(data, 'recording_id'),
        filename: _text(data, 'filename'),
        rawStatus: _text(data, 'status'),
        uploadedAt: _timestamp(data, 'uploaded_at'),
        lastSuccessfulAnalysisAt: _nullableTimestamp(
          data,
          'last_successful_analysis_at',
        ),
        resultsState: _resultsState(data),
        detectionCounts: _detectionCounts(data),
      ),
      'detection' => ChatDetectionSource._(
        sourceId: sourceId,
        recordingId: _text(data, 'recording_id'),
        filename: _text(data, 'filename'),
        speciesName: _text(data, 'species_name'),
        confidence: _confidence(data, 'confidence'),
        startSeconds: _number(data, 'start_seconds'),
        endSeconds: _number(data, 'end_seconds'),
        lastSuccessfulAnalysisAt: _timestamp(
          data,
          'last_successful_analysis_at',
        ),
        resultsState: _resultsState(data, detection: true),
      ),
      _ => throw const FormatException('Unbekannte Chat-Quellenart.'),
    };
  }
}

final class ChatRecordingListSource extends ChatSource {
  final int total;
  final int limit;
  final int offset;
  final int returnedCount;
  final bool hasMore;

  const ChatRecordingListSource._({
    required String sourceId,
    required this.total,
    required this.limit,
    required this.offset,
    required this.returnedCount,
    required this.hasMore,
  }) : super._(sourceId);

  @override
  ChatSourceKind get kind => ChatSourceKind.recordingList;
}

final class ChatRecordingSource extends ChatSource {
  final String recordingId;
  final String filename;
  final String rawStatus;
  final DateTime uploadedAt;
  final DateTime? lastSuccessfulAnalysisAt;
  final AnalysisResultsState resultsState;
  final ChatDetectionCounts? detectionCounts;

  const ChatRecordingSource._({
    required String sourceId,
    required this.recordingId,
    required this.filename,
    required this.rawStatus,
    required this.uploadedAt,
    required this.lastSuccessfulAnalysisAt,
    required this.resultsState,
    required this.detectionCounts,
  }) : super._(sourceId);

  @override
  ChatSourceKind get kind => ChatSourceKind.recording;

  RecordingStatus get status => RecordingStatus.fromValue(rawStatus);
}

final class ChatDetectionCounts {
  final int totalDetections;
  final int matchingDetections;
  final double minConfidence;

  const ChatDetectionCounts._({
    required this.totalDetections,
    required this.matchingDetections,
    required this.minConfidence,
  });
}

final class ChatDetectionSource extends ChatSource {
  final String recordingId;
  final String filename;
  final String speciesName;
  final double confidence;
  final double startSeconds;
  final double endSeconds;
  final DateTime lastSuccessfulAnalysisAt;
  final AnalysisResultsState resultsState;

  const ChatDetectionSource._({
    required String sourceId,
    required this.recordingId,
    required this.filename,
    required this.speciesName,
    required this.confidence,
    required this.startSeconds,
    required this.endSeconds,
    required this.lastSuccessfulAnalysisAt,
    required this.resultsState,
  }) : super._(sourceId);

  @override
  ChatSourceKind get kind => ChatSourceKind.detection;
}

String _text(Map<String, dynamic> json, String field, {int? maxLength}) {
  final value = json[field];
  if (value is! String ||
      value.trim().isEmpty ||
      (maxLength != null && value.runes.length > maxLength)) {
    throw FormatException('Für "$field" wird gültiger Text erwartet.');
  }
  return value;
}

int _count(
  Map<String, dynamic> json,
  String field, {
  int minimum = 0,
  int? maximum,
}) {
  final value = json[field];
  if (value is! int ||
      value < minimum ||
      (maximum != null && value > maximum)) {
    throw FormatException(
      'Für "$field" wird eine gültige ganze Zahl erwartet.',
    );
  }
  return value;
}

bool _boolean(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! bool) {
    throw FormatException('Für "$field" wird ein Wahrheitswert erwartet.');
  }
  return value;
}

double _number(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! num || !value.toDouble().isFinite) {
    throw FormatException('Für "$field" wird eine endliche Zahl erwartet.');
  }
  return value.toDouble();
}

double _confidence(Map<String, dynamic> json, String field) {
  final value = _number(json, field);
  if (value < 0 || value > 1) {
    throw FormatException(
      'Für "$field" wird ein Wert zwischen 0 und 1 erwartet.',
    );
  }
  return value;
}

DateTime _timestamp(Map<String, dynamic> json, String field) {
  final value = DateTime.tryParse(_text(json, field));
  if (value == null) {
    throw FormatException('Der Zeitpunkt "$field" ist ungültig.');
  }
  return value;
}

DateTime? _nullableTimestamp(Map<String, dynamic> json, String field) {
  if (!json.containsKey(field)) {
    throw FormatException('Der Zeitpunkt "$field" fehlt.');
  }
  return json[field] == null ? null : _timestamp(json, field);
}

AnalysisResultsState _resultsState(
  Map<String, dynamic> json, {
  bool detection = false,
}) {
  return switch (json['results_state']) {
    'none' when !detection => AnalysisResultsState.none,
    'current' => AnalysisResultsState.current,
    'previous' => AnalysisResultsState.previous,
    _ => throw const FormatException(
      'Unbekannter Ergebniszustand der Chat-Quelle.',
    ),
  };
}

ChatDetectionCounts? _detectionCounts(Map<String, dynamic> json) {
  const fields = ['total_detections', 'matching_detections', 'min_confidence'];
  if (!fields.any(json.containsKey)) return null;
  if (!fields.every(json.containsKey)) {
    throw const FormatException(
      'Die Filterzählungen einer Chat-Quelle sind unvollständig.',
    );
  }
  return ChatDetectionCounts._(
    totalDetections: _count(json, 'total_detections'),
    matchingDetections: _count(json, 'matching_detections'),
    minConfidence: _confidence(json, 'min_confidence'),
  );
}
