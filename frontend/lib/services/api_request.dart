import 'dart:async';

import 'package:http/http.dart' as http;

/// Es fehlt eine rechtzeitige Antwort; es liegt kein HTTP-Fehlerstatus vor.
class ApiTimeoutException implements Exception {
  final String message;

  const ApiTimeoutException(this.message);

  @override
  String toString() => 'ApiTimeoutException: $message';
}

/// Ein Zeitlimit für Senden UND vollständiges Lesen der Antwort.
Future<http.Response> sendApiRequest({
  required http.Client client,
  required http.BaseRequest Function(Future<void> abortTrigger) buildRequest,
  required Duration timeout,
  required String timeoutMessage,
}) {
  // Der Completer verbindet das Zeitlimit mit der konkreten HTTP-Anfrage.
  // Sobald er abgeschlossen wird, erhält die Anfrage ihr Abbruchsignal.
  final abort = Completer<void>();

  Future<http.Response> sendAndRead() async {
    final request = buildRequest(abort.future);
    final response = await client.send(request);
    return http.Response.fromStream(response);
  }

  return sendAndRead().timeout(
    timeout,
    onTimeout: () {
      // Nur diese Anfrage abbrechen. Der gemeinsame Client bleibt nutzbar.
      // Bereits angenommene Backend-Aufträge werden dadurch nicht rückgängig.
      abort.complete();
      throw ApiTimeoutException(timeoutMessage);
    },
  );
}
