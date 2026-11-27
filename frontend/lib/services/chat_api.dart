// Kapselt den HTTP-Aufruf für eine einzelne Chatfrage.

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/chat_response.dart';
import 'api_request.dart';

/// Meldet eine vom Backend abgewiesene Chatfrage mit HTTP-Status und optionalem
/// Fehlercode.
class ChatApiException implements Exception {
  final int statusCode;
  final String? code;
  final String message;

  /// Übernimmt HTTP-Status, Fehlercode und Meldung einer abgewiesenen Chat-Anfrage.
  const ChatApiException({
    required this.statusCode,
    this.code,
    required this.message,
  });

  /// Formatiert die Angaben zum HTTP-Fehler als Text.
  @override
  String toString() => 'ChatApiException($statusCode, $code): $message';
}

/// Meldet, dass die Verbindung zum Chat-Backend nicht hergestellt werden
/// konnte.
class ChatConnectionException implements Exception {
  final String message;

  /// Hält den Hinweis fest, dass keine Verbindung zum Chat aufgebaut werden konnte.
  const ChatConnectionException([
    this.message =
        'Die Verbindung zum Backend konnte nicht hergestellt werden. Bitte prüfe, ob es läuft.',
  ]);

  /// Formatiert den Verbindungsfehler einschließlich Meldung als Text.
  @override
  String toString() => 'ChatConnectionException: $message';
}

/// Sendet eine Frage an das Backend und liefert die geprüfte Antwort samt
/// Quellen.
class ChatApi {
  final http.Client client;
  final Uri baseUrl;
  final Duration requestTimeout;

  /// Konfiguriert HTTP-Client, Backend-Adresse und Zeitlimit für Chatfragen.
  ChatApi({
    required this.client,
    required this.baseUrl,
    this.requestTimeout = const Duration(seconds: 100),
  }) {
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
        requestTimeout,
        'requestTimeout',
        'Muss positiv sein.',
      );
    }
  }

  /// Sendet eine einzelne Frage an das Backend und liest Antworttext und Quellen ein.
  Future<ChatResponse> ask(String question) async {
    if (question.trim().isEmpty || question.runes.length > 4000) {
      throw ArgumentError.value(
        null,
        'question',
        'Die Frage muss 1 bis 4000 Zeichen enthalten.',
      );
    }
    try {
      // Der Request enthält nur die aktuelle Frage. Gespeicherte Aufnahmen und ihre
      // Ergebnisse liest der Agent über seine Werkzeuge im Backend.
      final response = await sendApiRequest(
        client: client,
        buildRequest: (abortTrigger) =>
            http.AbortableRequest(
                'POST',
                baseUrl.resolve('/chat'),
                abortTrigger: abortTrigger,
              )
              ..followRedirects = false
              ..headers['Content-Type'] = 'application/json; charset=utf-8'
              ..headers['Accept'] = 'application/json'
              ..bodyBytes = utf8.encode(jsonEncode({'question': question})),
        timeout: requestTimeout,
        timeoutMessage:
            'Die Antwort auf deine Frage hat zu lange gedauert. '
            'Das Backend könnte sie noch bearbeiten. Es wird keine neue Anfrage automatisch gesendet.',
      );
      if (response.statusCode != 200) throw _httpError(response);
      try {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException(
            'Die Chat-Antwort muss ein JSON-Objekt sein.',
          );
        }
        return ChatResponse.fromJson(decoded);
      } on FormatException {
        throw const FormatException(
          'Die Chat-Antwort des Backends hat ein ungültiges Format.',
        );
      }
    } on http.ClientException {
      throw const ChatConnectionException();
    }
  }

  /// Übersetzt eine HTTP-Fehlerantwort des Chats in eine anzeigbare Ausnahme.
  ChatApiException _httpError(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'];
        if (detail is Map<String, dynamic>) {
          final code = detail['code'];
          final message = detail['message'];
          if (_validErrorText(code, 200) && _validErrorText(message, 2000)) {
            return ChatApiException(
              statusCode: response.statusCode,
              code: code as String,
              message: message as String,
            );
          }
        }
      }
    } on FormatException {
      // Fehlerlisten, HTML und ungültige Fehlerantworten erhalten einen festen Text.
    }
    final message = switch (response.statusCode) {
      409 =>
        'Der Datenbestand hat sich geändert. Bitte stelle die Frage erneut.',
      422 =>
        'Die Frage konnte nicht angenommen werden. Bitte prüfe deine Eingabe.',
      502 => 'Das Sprachmodell konnte die Frage gerade nicht beantworten.',
      503 =>
        'Der Chat ist im Backend noch nicht eingerichtet oder gerade nicht verfügbar.',
      504 => 'Die Beantwortung der Frage hat im Backend zu lange gedauert.',
      _ =>
        'Die Frage konnte nicht beantwortet werden (HTTP ${response.statusCode}).',
    };
    return ChatApiException(statusCode: response.statusCode, message: message);
  }
}

/// Prüft Länge und Inhalt eines Textfeldes aus der Fehlerantwort.
bool _validErrorText(Object? value, int maximum) =>
    value is String && value.trim().isNotEmpty && value.runes.length <= maximum;
