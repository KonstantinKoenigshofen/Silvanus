import 'recording.dart';

/// Herkunft des erfolgreichen Ergebnisstands, unabhängig von der Trefferzahl.
enum AnalysisResultsState { none, current, previous }

class AudioDetection {
  final String speciesName;
  final double startSeconds;
  final double endSeconds;
  final double confidence;

  const AudioDetection._({
    required this.speciesName,
    required this.startSeconds,
    required this.endSeconds,
    required this.confidence,
  });

  factory AudioDetection.fromJson(Map<String, dynamic> json) {
    final speciesName = json['species_name'];
    if (speciesName is! String || speciesName.trim().isEmpty) {
      throw const FormatException('Der Artname fehlt oder ist kein Text.');
    }
    return AudioDetection._(
      speciesName: speciesName,
      startSeconds: _finiteNumber(json, 'start_seconds'),
      endSeconds: _finiteNumber(json, 'end_seconds'),
      confidence: _finiteNumber(json, 'confidence'),
    );
  }
}

/// Ein unveränderlicher Snapshot aus GET /recordings/{id}/detections.
class AnalysisResults {
  final String? recordingId;
  final RecordingStatus status;
  final String? rawStatus;
  final DateTime? lastSuccessfulAnalysisAt;
  final AnalysisResultsState resultsState;
  final List<AudioDetection> detections;

  const AnalysisResults._({
    required this.recordingId,
    required this.status,
    required this.rawStatus,
    required this.lastSuccessfulAnalysisAt,
    required this.resultsState,
    required this.detections,
  });

  factory AnalysisResults.fromJson(Map<String, dynamic> json) {
    final resultsState = switch (json['results_state']) {
      'none' => AnalysisResultsState.none,
      'current' => AnalysisResultsState.current,
      'previous' => AnalysisResultsState.previous,
      _ => throw const FormatException('Unbekannter Ergebniszustand.'),
    };
    final rawDetections = json['detections'];
    if (rawDetections is! List) {
      throw const FormatException('Für die Treffer wird eine Liste erwartet.');
    }
    final recordingId = _optionalString(json, 'recording_id');
    if (recordingId != null && recordingId.trim().isEmpty) {
      throw const FormatException('Die Aufnahme-ID darf nicht leer sein.');
    }
    final rawStatus = _optionalString(json, 'status');
    final successfulAt = _optionalString(json, 'last_successful_analysis_at');
    final timestamp = successfulAt == null
        ? null
        : DateTime.tryParse(successfulAt);
    if (successfulAt != null && timestamp == null) {
      throw const FormatException('Der letzte Erfolgszeitpunkt ist ungültig.');
    }
    return AnalysisResults._(
      recordingId: recordingId,
      status: RecordingStatus.fromValue(rawStatus),
      rawStatus: rawStatus,
      lastSuccessfulAnalysisAt: timestamp,
      resultsState: resultsState,
      detections: List<AudioDetection>.unmodifiable(
        rawDetections.map((item) {
          if (item is! Map<String, dynamic>) {
            throw const FormatException(
              'Ein Treffer muss ein JSON-Objekt sein.',
            );
          }
          return AudioDetection.fromJson(item);
        }),
      ),
    );
  }
}

double _finiteNumber(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! num || !value.toDouble().isFinite) {
    throw FormatException('Für "$field" wird eine endliche Zahl erwartet.');
  }
  return value.toDouble();
}

String? _optionalString(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Für "$field" wird Text erwartet.');
  }
  return value;
}
