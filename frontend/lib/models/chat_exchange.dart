// Definiert den Zustand einer einzelnen Frage im sichtbaren Chatverlauf.

import 'chat_response.dart';

// Ein Eintrag erscheint schon beim Absenden im Chat. Sein Status bestimmt, ob
// die Karte einen Wartehinweis, eine Antwort mit Quellen oder einen Fehler zeigt.
enum ChatExchangeStatus { sending, answered, failed }

/// Unterscheidet die Fehlerarten, auf die der Chatverlauf reagieren kann.
enum ChatFailureKind { http, connection, timeout, invalidResponse, unexpected }

/// Öffentliche Rückmeldung für genau eine fehlgeschlagene Frage.
class ChatFailure {
  final ChatFailureKind kind;
  final String message;
  final int? statusCode;
  final String? code;

  /// Fasst Fehlerart, Meldung und mögliche HTTP-Angaben zu einer fehlgeschlagenen Frage
  /// zusammen.
  const ChatFailure({
    required this.kind,
    required this.message,
    this.statusCode,
    this.code,
  });
}

/// Ein unveränderlicher Eintrag im sichtbaren Verlauf dieses Controllers.
class ChatExchange {
  final int id;
  final String question;
  final ChatExchangeStatus status;
  final ChatResponse? response;
  final ChatFailure? failure;

  /// Legt einen Verlaufseintrag für eine soeben abgesendete Frage an.
  const ChatExchange.sending({required this.id, required this.question})
    : status = ChatExchangeStatus.sending,
      response = null,
      failure = null;

  /// Verknüpft die Frage unter derselben ID mit ihrer eingetroffenen Antwort.
  const ChatExchange.answered({
    required this.id,
    required this.question,
    required ChatResponse this.response,
  }) : status = ChatExchangeStatus.answered,
       failure = null;

  /// Verknüpft die Frage unter derselben ID mit der Rückmeldung zum Fehler.
  const ChatExchange.failed({
    required this.id,
    required this.question,
    required ChatFailure this.failure,
  }) : status = ChatExchangeStatus.failed,
       response = null;
}
