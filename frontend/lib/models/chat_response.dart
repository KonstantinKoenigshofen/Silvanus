// Liest Chatantworten und prüft die mitgelieferten Quellen nach Typ.

import 'analysis_results.dart';
import 'recording.dart';

/// Unterscheidet Bestandsübersicht, Aufnahme und Artentreffer als Quelle.
enum ChatSourceKind { recordingList, recording, detection }

/// Antwort und Quellensnapshots genau eines POST-/chat-Aufrufs.
class ChatResponse {
  final String answer;
  final String? comparisonNote;
  final List<ChatSource> sources;

  /// Hält den Antworttext mit seinen Quellen und einem optionalen Vergleichshinweis zusammen.
  const ChatResponse._({
    required this.answer,
    required this.sources,
    this.comparisonNote,
  });

  /// Prüft die Chatantwort und wandelt jede mitgelieferte Quelle in ihren Dart-Typ um.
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

  /// Übernimmt die Kennung, über die diese Quelle innerhalb der Antwort zitiert wird.
  const ChatSource._(this.sourceId);

  /// Gibt an, ob der Beleg eine Aufnahmenliste, eine Aufnahme oder einen Treffer beschreibt.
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

/// Belegt den Umfang der gelesenen Aufnahmenliste und der ausgewerteten Seite.
final class ChatRecordingListSource extends ChatSource {
  final int total;
  final int limit;
  final int offset;
  final int returnedCount;
  final bool hasMore;

  /// Speichert die Seitenangaben der Aufnahmenliste, auf die sich die Antwort stützt.
  const ChatRecordingListSource._({
    required String sourceId,
    required this.total,
    required this.limit,
    required this.offset,
    required this.returnedCount,
    required this.hasMore,
  }) : super._(sourceId);

  /// Kennzeichnet die Quelle als Übersicht mehrerer Aufnahmen.
  @override
  ChatSourceKind get kind => ChatSourceKind.recordingList;
}

/// Belegt Metadaten und Ergebnisstand einer Aufnahme, optional mit
/// Trefferzählung.
final class ChatRecordingSource extends ChatSource {
  final String recordingId;
  final String filename;
  final String rawStatus;
  final DateTime uploadedAt;
  final DateTime? lastSuccessfulAnalysisAt;
  final AnalysisResultsState resultsState;
  final ChatDetectionCounts? detectionCounts;

  /// Speichert die Metadaten einer zitierten Aufnahme zum Zeitpunkt der Antwort.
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

  /// Kennzeichnet die Quelle als Beleg für eine einzelne Aufnahme.
  @override
  ChatSourceKind get kind => ChatSourceKind.recording;

  /// Übersetzt den gespeicherten Statuswert in den Aufnahmestatus der Oberfläche.
  RecordingStatus get status => RecordingStatus.fromValue(rawStatus);
}

/// Hält die Gesamtzahl und die anhand der Konfidenzschwelle gefilterte
/// Trefferzahl fest.
final class ChatDetectionCounts {
  final int totalDetections;
  final int matchingDetections;
  final double minConfidence;

  /// Bündelt Trefferzahl, Zahl der passenden Treffer und verwendete Konfidenzschwelle.
  const ChatDetectionCounts._({
    required this.totalDetections,
    required this.matchingDetections,
    required this.minConfidence,
  });
}

/// Belegt einen Artentreffer mit Konfidenz, Zeitabschnitt und zugehöriger
/// Aufnahme.
final class ChatDetectionSource extends ChatSource {
  final String recordingId;
  final String filename;
  final String speciesName;
  final double confidence;
  final double startSeconds;
  final double endSeconds;
  final DateTime lastSuccessfulAnalysisAt;
  final AnalysisResultsState resultsState;

  /// Hält die Angaben zu einem zitierten Modelltreffer und seiner Position in der WAV fest.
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

  /// Kennzeichnet die Quelle als Beleg für einen einzelnen Treffer.
  @override
  ChatSourceKind get kind => ChatSourceKind.detection;
}

/// Liest ein erforderliches Textfeld und prüft bei Bedarf die zulässige Zeichenzahl.
String _text(Map<String, dynamic> json, String field, {int? maxLength}) {
  final value = json[field];
  if (value is! String ||
      value.trim().isEmpty ||
      (maxLength != null && value.runes.length > maxLength)) {
    throw FormatException('Für "$field" wird gültiger Text erwartet.');
  }
  return value;
}

/// Liest eine ganze Zahl und prüft die für das betreffende Quellenfeld geltenden Grenzen.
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

/// Liest ein Feld, dessen JSON-Wert ausdrücklich wahr oder falsch sein muss.
bool _boolean(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! bool) {
    throw FormatException('Für "$field" wird ein Wahrheitswert erwartet.');
  }
  return value;
}

/// Liest einen endlichen Zahlenwert für die Daten der Quelle.
double _number(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! num || !value.toDouble().isFinite) {
    throw FormatException('Für "$field" wird eine endliche Zahl erwartet.');
  }
  return value.toDouble();
}

/// Liest einen Konfidenzwert und prüft, ob er zwischen null und eins liegt.
double _confidence(Map<String, dynamic> json, String field) {
  final value = _number(json, field);
  if (value < 0 || value > 1) {
    throw FormatException(
      'Für "$field" wird ein Wert zwischen 0 und 1 erwartet.',
    );
  }
  return value;
}

/// Wandelt ein erforderliches Zeitfeld der Quelle in ein Dart-Datum um.
DateTime _timestamp(Map<String, dynamic> json, String field) {
  final value = DateTime.tryParse(_text(json, field));
  if (value == null) {
    throw FormatException('Der Zeitpunkt "$field" ist ungültig.');
  }
  return value;
}

/// Liest einen Zeitpunkt, dessen Feld vorhanden sein muss, aber null enthalten darf.
DateTime? _nullableTimestamp(Map<String, dynamic> json, String field) {
  if (!json.containsKey(field)) {
    throw FormatException('Der Zeitpunkt "$field" fehlt.');
  }
  return json[field] == null ? null : _timestamp(json, field);
}

/// Ordnet der Quelle einen Ergebniszustand zu und prüft, ob er zu einem Treffer passt.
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

/// Liest die optionalen Filterzählungen und prüft, dass die zugehörigen Felder zusammenpassen.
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
