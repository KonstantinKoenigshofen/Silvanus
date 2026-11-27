// Liest Treffer, Ergebnisstand und Herkunft aus der Backend-Antwort.

import 'recording.dart';

/// Herkunft des erfolgreichen Ergebnisstands, unabhängig von der Trefferzahl.
enum AnalysisResultsState { none, current, previous }

/// Enthält die im Ergebnisdialog verwendete Modellkennung, Version und
/// Konfidenzschwelle.
class AnalysisProvenance {
  final String modelId;
  final String modelVersion;
  final double? confidenceThreshold;

  /// Hält Modell, Version und optionale Konfidenzschwelle eines Ergebnisstands zusammen.
  const AnalysisProvenance._(
    this.modelId,
    this.modelVersion,
    this.confidenceThreshold,
  );

  /// Liest die für den Ergebnisdialog relevanten Modellangaben aus der Backend-Antwort.
  factory AnalysisProvenance.fromJson(Map<String, dynamic> json) {
    final modelId = json['model_id'];
    final modelVersion = json['model_version'];
    final settings = json['settings'];
    if (modelId is! String ||
        modelId.trim().isEmpty ||
        modelVersion is! String ||
        modelVersion.trim().isEmpty ||
        settings is! Map<String, dynamic>) {
      throw const FormatException('Ungültige Angaben zur Analyseherkunft.');
    }
    final threshold = settings['default_confidence_threshold'];
    return AnalysisProvenance._(
      modelId,
      modelVersion,
      threshold == null
          ? null
          : _finiteNumber(settings, 'default_confidence_threshold'),
    );
  }
}

/// BirdNET-Treffer mit Artname, Zeitintervall und Konfidenz.
class AudioDetection {
  final String speciesName;
  final double startSeconds;
  final double endSeconds;
  final double confidence;

  /// Verbindet Artname, Zeitfenster und Konfidenz zu einem einzelnen Modelltreffer.
  const AudioDetection._({
    required this.speciesName,
    required this.startSeconds,
    required this.endSeconds,
    required this.confidence,
  });

  /// Liest einen einzelnen Treffer samt Zeitgrenzen aus der JSON-Liste des Backends.
  factory AudioDetection.fromJson(Map<String, dynamic> json) {
    final speciesName = json['species_name'];
    if (speciesName is! String || speciesName.trim().isEmpty) {
      throw const FormatException('Der Artname fehlt oder ist kein Text.');
    }
    final startSeconds = _finiteNumber(json, 'start_seconds');
    final endSeconds = _finiteNumber(json, 'end_seconds');
    final confidence = _finiteNumber(json, 'confidence');
    if (startSeconds < 0 || endSeconds <= startSeconds) {
      throw const FormatException('Ungültiges Zeitintervall für den Treffer.');
    }
    if (confidence < 0 || confidence > 1) {
      throw const FormatException('Die Konfidenz muss zwischen 0 und 1 liegen.');
    }
    return AudioDetection._(
      speciesName: speciesName,
      startSeconds: startSeconds,
      endSeconds: endSeconds,
      confidence: confidence,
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
  final AnalysisProvenance? provenance;
  final List<AudioDetection> detections;

  /// Bündelt Status, Herkunft und Treffer einer Analyse für die Anzeige.
  const AnalysisResults._({
    required this.recordingId,
    required this.status,
    required this.rawStatus,
    required this.lastSuccessfulAnalysisAt,
    required this.resultsState,
    required this.provenance,
    required this.detections,
  });

  /// Prüft die Antwort des Trefferendpunkts und baut daraus den Ergebnisstand für den Dialog.
  factory AnalysisResults.fromJson(Map<String, dynamic> json) {
    // Eine leere Trefferliste kann auch das Ergebnis einer erfolgreichen Analyse
    // sein. results_state sagt der Oberfläche, welcher Fall tatsächlich vorliegt.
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
    final provenance = json['analysis_provenance'];
    if (provenance != null && provenance is! Map<String, dynamic>) {
      throw const FormatException('Ungültiges Format der Analyseherkunft.');
    }
    return AnalysisResults._(
      recordingId: recordingId,
      status: RecordingStatus.fromValue(rawStatus),
      rawStatus: rawStatus,
      lastSuccessfulAnalysisAt: timestamp,
      resultsState: resultsState,
      provenance: provenance == null
          ? null
          : AnalysisProvenance.fromJson(provenance as Map<String, dynamic>),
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

/// Liest einen numerischen Feldwert und weist unendliche oder ungültige Werte zurück.
double _finiteNumber(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is! num || !value.toDouble().isFinite) {
    throw FormatException('Für "$field" wird eine endliche Zahl erwartet.');
  }
  return value.toDouble();
}

/// Liest ein optionales Textfeld und meldet unerwartete Datentypen.
String? _optionalString(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Für "$field" wird Text erwartet.');
  }
  return value;
}
