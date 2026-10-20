
import 'dart:convert';

import 'package:http/http.dart' as http;




class AnalysisApiException implements Exception {
  final int statusCode;
  final String message;

  const AnalysisApiException({
    required this.statusCode,
    required this.message,
  });

  @override
  String toString() {
    return 'AnalysisApiException($statusCode): $message';
  }
}


class AnalysisApi {
  final http.Client client;
  final Uri baseUrl;

  AnalysisApi({
    required this.client,
    required this.baseUrl,
  });

  Future<void> startAnalysis(
    String recordingId, {
    bool reanalyze = false,
  }) async {
    // 1. URL des Analyse-Endpunkts erstellen
    final uri = baseUrl.resolve(
      '/recordings/${Uri.encodeComponent(recordingId)}/analyze',
    );

    // 2. HTTP-Anfrage an FastAPI senden
    final response = await client.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'reanalyze': reanalyze,
      }),
    );

    // 3. Prüfen, ob das Backend den Auftrag angenommen hat
    if (response.statusCode != 202) {
      // Standardmeldung, falls die Serverantwort
      // keine auswertbare Fehlermeldung enthält
      var message =
          'Analyseauftrag fehlgeschlagen '
          '(HTTP ${response.statusCode})';

      try {
        // FastAPI gibt Fehler üblicherweise
        // als JSON mit einem "detail"-Feld zurück.
        final decoded = jsonDecode(response.body);

        if (decoded is Map<String, dynamic> &&
            decoded['detail'] is String) {
          message = decoded['detail'] as String;
        }
      } on FormatException {
        // Bei ungültigem JSON verwenden wir
        // die Standardmeldung.
      }

      throw AnalysisApiException(
        statusCode: response.statusCode,
        message: message,
      );
    }

  }
}
