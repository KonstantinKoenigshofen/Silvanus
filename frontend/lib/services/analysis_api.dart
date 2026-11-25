import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_request.dart';
import '../models/analysis_results.dart';

class AnalysisApiException implements Exception {
  final int statusCode;
  final String message;

  const AnalysisApiException({required this.statusCode, required this.message});

  @override
  String toString() {
    return 'AnalysisApiException($statusCode): $message';
  }
}

class AnalysisApi {
  final http.Client client;
  final Uri baseUrl;
  final Duration requestTimeout;

  AnalysisApi({
    required this.client,
    required this.baseUrl,
    this.requestTimeout = const Duration(seconds: 10),
  });

  Future<String?> startAnalysis(
    String recordingId, {
    bool reanalyze = false,
  }) async {
    // 1. URL des Analyse-Endpunkts erstellen
    final uri = baseUrl.resolve(
      '/recordings/${Uri.encodeComponent(recordingId)}/analyze',
    );

    // 2. HTTP-Anfrage an FastAPI senden
    final response = await sendApiRequest(
      client: client,
      buildRequest: (abortTrigger) =>
          http.AbortableRequest('POST', uri, abortTrigger: abortTrigger)
            ..headers['Content-Type'] = 'application/json'
            ..body = jsonEncode({'reanalyze': reanalyze}),
      timeout: requestTimeout,
      timeoutMessage:
          'Zeitüberschreitung beim Analyseauftrag. '
          'Er könnte bereits angenommen worden sein. '
          'Die Aufnahmenliste wird aktualisiert.',
    );

    // 3. Prüfen, ob das Backend den Auftrag angenommen hat
    if (response.statusCode != 202) {
      throw AnalysisApiException(
        statusCode: response.statusCode,
        message: _readErrorMessage(
          response,
          'Analyseauftrag fehlgeschlagen '
          '(HTTP ${response.statusCode})',
        ),
      );
    }

    // Die Versuchs-ID aus HTTP 202 verbindet diesen Start mit späteren Statusmeldungen zu derselben Aufnahme.
    try {
      final decoded = jsonDecode(response.body);

      if (decoded is Map<String, dynamic>) {
        final attemptId = decoded['analysis_attempt_id'];

        if (attemptId is String && attemptId.isNotEmpty) {
          return attemptId;
        }
      }
    } on FormatException {
      // Ältere simulierte Antworten enthalten
      // möglicherweise kein gültiges JSON.
    }

    // Vorläufige Abwärtskompatibilität.
    return null;
  }

  Future<AnalysisResults> getDetections(String recordingId) async {
    // 1. URL des Ergebnis-Endpunkts erstellen
    final uri = baseUrl.resolve(
      '/recordings/${Uri.encodeComponent(recordingId)}/detections',
    );

    // 2. Ergebnisse vom FastAPI-Backend abrufen
    final response = await sendApiRequest(
      client: client,
      buildRequest: (abortTrigger) =>
          http.AbortableRequest('GET', uri, abortTrigger: abortTrigger),
      timeout: requestTimeout,
      timeoutMessage:
          'Zeitüberschreitung beim Laden der Analyseergebnisse. '
          'Bitte versuche es erneut.',
    );

    // 3. HTTP-Status prüfen
    if (response.statusCode != 200) {
      throw AnalysisApiException(
        statusCode: response.statusCode,
        message: _readErrorMessage(
          response,
          'Analyseergebnisse konnten nicht geladen werden '
          '(HTTP ${response.statusCode})',
        ),
      );
    }

    // 4. JSON-Antwort einlesen
    final decoded = jsonDecode(response.body);

    // 5. Sicherstellen, dass wir ein JSON-Objekt erhalten
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Ungültiges Format der Analyseergebnisse');
    }

    // 6. JSON an der API-Grenze in typisierte Ergebnisdaten umwandeln.
    return AnalysisResults.fromJson(decoded);
  }

  String _readErrorMessage(http.Response response, String fallbackMessage) {
    try {
      final decoded = jsonDecode(response.body);

      if (decoded is Map<String, dynamic> && decoded['detail'] is String) {
        return decoded['detail'] as String;
      }
    } on FormatException {
      // Ungültiges JSON:
      // Wir verwenden die Standardmeldung.
    }

    return fallbackMessage;
  }
}
