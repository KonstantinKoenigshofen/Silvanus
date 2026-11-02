import 'chat_response.dart';

enum ChatExchangeStatus { sending, answered, failed }

enum ChatFailureKind { http, connection, timeout, invalidResponse, unexpected }

/// Öffentliche Rückmeldung für genau eine fehlgeschlagene Frage.
class ChatFailure {
  final ChatFailureKind kind;
  final String message;
  final int? statusCode;
  final String? code;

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

  const ChatExchange.sending({required this.id, required this.question})
    : status = ChatExchangeStatus.sending,
      response = null,
      failure = null;

  const ChatExchange.answered({
    required this.id,
    required this.question,
    required ChatResponse this.response,
  }) : status = ChatExchangeStatus.answered,
       failure = null;

  const ChatExchange.failed({
    required this.id,
    required this.question,
    required ChatFailure this.failure,
  }) : status = ChatExchangeStatus.failed,
       response = null;
}
