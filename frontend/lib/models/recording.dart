/// Der vom Backend gemeldete Zustand einer Aufnahme.
enum RecordingStatus {
  uploaded,
  queued,
  processing,
  done,
  failed,
  unknown;

  static RecordingStatus fromValue(String? value) => switch (value) {
    'uploaded' => RecordingStatus.uploaded,
    'queued' => RecordingStatus.queued,
    'processing' => RecordingStatus.processing,
    'done' => RecordingStatus.done,
    'failed' => RecordingStatus.failed,
    _ => RecordingStatus.unknown,
  };
}

/// Die Entscheidung über den Analyseauftrag beim Upload.
enum UploadAnalysisStatus {
  queued,
  notQueued,
  unknown;

  static UploadAnalysisStatus fromValue(String? value) => switch (value) {
    'queued' => UploadAnalysisStatus.queued,
    'not_queued' => UploadAnalysisStatus.notQueued,
    _ => UploadAnalysisStatus.unknown,
  };
}

/// Ein unveränderlicher Datensatz aus GET /recordings.
class Recording {
  final String id;
  final String? filename;
  final RecordingStatus status;
  final String? rawStatus;
  final DateTime? uploadedAt;

  /// ISO-Zeit mit dem UTC-Versatz am Aufnahmeort. DateTime.parse würde
  /// den mitgelieferten Versatz bei der Umrechnung nach UTC verlieren.
  final String? recordedAt;
  final String? location;
  final DateTime? analysisQueuedAt;
  final String? currentAnalysisAttemptId;
  final String? lastCompletedAnalysisAttemptId;

  const Recording._({
    required this.id,
    required this.filename,
    required this.status,
    required this.rawStatus,
    required this.uploadedAt,
    required this.recordedAt,
    required this.location,
    required this.analysisQueuedAt,
    required this.currentAnalysisAttemptId,
    required this.lastCompletedAnalysisAttemptId,
  });

  // Hier werden die Feldnamen der Python-API in ein Dart-Objekt übersetzt.
  // Die View kann danach etwa recording.filename oder recording.status verwenden.
  factory Recording.fromJson(Map<String, dynamic> json) {
    final rawStatus = _optionalString(json, 'status');
    return Recording._(
      id: _recordingId(json),
      filename: _optionalString(json, 'filename'),
      status: RecordingStatus.fromValue(rawStatus),
      rawStatus: rawStatus,
      uploadedAt: _optionalDateTime(json, 'uploaded_at'),
      recordedAt: _optionalString(json, 'recorded_at'),
      location: _optionalString(json, 'location'),
      analysisQueuedAt: _optionalDateTime(json, 'analysis_queued_at'),
      currentAnalysisAttemptId: _optionalString(
        json,
        'current_analysis_attempt_id',
      ),
      lastCompletedAnalysisAttemptId: _optionalString(
        json,
        'last_completed_analysis_attempt_id',
      ),
    );
  }

  bool get isAnalysisPending =>
      status == RecordingStatus.queued || status == RecordingStatus.processing;

  bool get isAnalysisFinished =>
      status == RecordingStatus.done || status == RecordingStatus.failed;
}

/// Eine Uploadbestätigung enthält weniger Aufnahmemetadaten als die Liste.
/// Der Analysestatus ist unabhängig vom anfänglichen Aufnahmestatus.
class RecordingUploadResult {
  final String id;
  final RecordingStatus status;
  final String? rawStatus;
  final UploadAnalysisStatus analysisStatus;
  final String? rawAnalysisStatus;
  final String? analysisAttemptId;
  final String? analysisError;

  const RecordingUploadResult._({
    required this.id,
    required this.status,
    required this.rawStatus,
    required this.analysisStatus,
    required this.rawAnalysisStatus,
    required this.analysisAttemptId,
    required this.analysisError,
  });

  factory RecordingUploadResult.fromJson(Map<String, dynamic> json) {
    final rawStatus = _optionalString(json, 'status');
    final rawAnalysisStatus = _optionalString(json, 'analysis_status');
    return RecordingUploadResult._(
      id: _recordingId(json),
      status: RecordingStatus.fromValue(rawStatus),
      rawStatus: rawStatus,
      analysisStatus: UploadAnalysisStatus.fromValue(rawAnalysisStatus),
      rawAnalysisStatus: rawAnalysisStatus,
      analysisAttemptId: _optionalString(json, 'analysis_attempt_id'),
      analysisError: _optionalString(json, 'analysis_error'),
    );
  }
}

String _recordingId(Map<String, dynamic> json) {
  final id = _optionalString(json, 'id');
  if (id == null || id.trim().isEmpty) {
    throw const FormatException('Aufnahme-ID fehlt oder ist leer.');
  }
  return id;
}

String? _optionalString(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Für "$field" wird eine Zeichenkette erwartet.');
  }
  return value;
}

DateTime? _optionalDateTime(Map<String, dynamic> json, String field) {
  final value = _optionalString(json, field);
  if (value == null) return null;
  final dateTime = DateTime.tryParse(value);
  if (dateTime == null) {
    throw FormatException('Ungültige Zeitangabe für "$field".');
  }
  return dateTime;
}
