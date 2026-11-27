// Kapselt die HTTP-Aufrufe für Analysestart und Ergebnisabruf.

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_request.dart';
import '../models/analysis_results.dart';

/// Meldet eine fehlgeschlagene Analyseanfrage mit HTTP-Status und optionalem Fehlercode.
class AnalysisApiException implements Exception {
  final int statusCode;
  final String? code;
  final String message;

  const AnalysisApiException({
    required this.statusCode,
    this.code,
    required this.message,
  });

  /// Gibt den Analysefehler als lesbaren Text zurück.
  @override
  String toString() {
    return 'AnalysisApiException($statusCode): $message';
  }
}

/// Übersetzt Analyseaktionen der Oberfläche in HTTP-Anfragen und liest die
/// Antworten ein.
class AnalysisApi {
  final http.Client client;
  final Uri baseUrl;
  final Duration requestTimeout;

  /// Verbindet Analyseaufrufe mit HTTP-Client, Backend-Adresse und Zeitlimit.
  AnalysisApi({
    required this.client,
    required this.baseUrl,
    this.requestTimeout = const Duration(seconds: 10),
  });

  /// Fordert einen Analyseversuch an und liest seine Kennung aus der Startbestätigung.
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
      throw _readError(
        response,
        'Analyseauftrag fehlgeschlagen (HTTP ${response.statusCode})',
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

  /// Ruft die gespeicherten Treffer einer Aufnahme ab und wandelt sie in AnalysisResults um.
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
      throw _readError(
        response,
        'Analyseergebnisse konnten nicht geladen werden '
        '(HTTP ${response.statusCode})',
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

  /// Liest textuelle und strukturierte Fehlermeldungen des Backends.
  AnalysisApiException _readError(
    http.Response response,
    String fallbackMessage,
  ) {
    String? code;
    var message = fallbackMessage;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'];
        if (detail is String) {
          message = detail;
        } else if (detail is Map<String, dynamic>) {
          final errorCode = detail['code'];
          final errorMessage = detail['message'];
          code = errorCode is String ? errorCode : null;
          if (errorMessage is String && errorMessage.trim().isNotEmpty) {
            message = errorMessage;
          }
        }
      }
    } on FormatException {
      // Ungültiges JSON erhält die Standardmeldung.
    }

    return AnalysisApiException(
      statusCode: response.statusCode,
      code: code,
      message: message,
    );
  }
}
