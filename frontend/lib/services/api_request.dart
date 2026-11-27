// Führt abbrechbare HTTP-Anfragen mit einem gemeinsamen Zeitlimit für Versand
// und Antwort aus.

import 'dart:async';

import 'package:http/http.dart' as http;

/// Es fehlt eine rechtzeitige Antwort; es liegt kein HTTP-Fehlerstatus vor.
class ApiTimeoutException implements Exception {
  final String message;

  /// Übernimmt den Hinweis für eine Anfrage, deren Zeitlimit abgelaufen ist.
  const ApiTimeoutException(this.message);

  /// Gibt die Zeitüberschreitung mit ihrer Meldung als Text zurück.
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

  /// Sendet die vorbereitete Anfrage und liest auch den Antwortinhalt vollständig ein.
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
