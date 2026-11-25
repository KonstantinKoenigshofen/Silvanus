import 'package:flutter/foundation.dart';

import '../models/chat_exchange.dart';
import '../services/api_request.dart';
import '../services/chat_api.dart';

/// Verwaltet einen lokalen Verlauf; jede Frage geht einzeln an das Backend.
class ChatController extends ChangeNotifier {
  final ChatApi _api;
  List<ChatExchange> _exchanges = const [];
  bool _isSending = false;
  bool _disposed = false;
  int _nextId = 1;
  String? _validationMessage;

  ChatController({required ChatApi api}) : _api = api;

  List<ChatExchange> get exchanges => _exchanges;
  bool get isSending => _isSending;
  String? get validationMessage => _validationMessage;

  /// true nur für eine erfolgreich übernommene Antwort.
  /// Weitere Sendewünsche während einer laufenden Anfrage werden ignoriert.
  Future<bool> send(String question) async {
    if (_disposed || _isSending) return false;

    final validation = question.trim().isEmpty
        ? 'Bitte gib eine Frage ein.'
        : question.runes.length > 4000
        ? 'Die Frage darf höchstens 4000 Zeichen enthalten.'
        : null;
    if (validation != null) {
      if (_validationMessage != validation) {
        _validationMessage = validation;
        notifyListeners();
      }
      return false;
    }

    final pending = ChatExchange.sending(id: _nextId++, question: question);
    _isSending = true;
    _validationMessage = null;
    _exchanges = List<ChatExchange>.unmodifiable([..._exchanges, pending]);
    notifyListeners();
    if (_disposed) return false;

    ChatExchange completed;
    bool succeeded;
    try {
      final response = await _api.ask(question);
      completed = ChatExchange.answered(
        id: pending.id,
        question: question,
        response: response,
      );
      succeeded = true;
    } catch (error) {
      completed = ChatExchange.failed(
        id: pending.id,
        question: question,
        failure: _failureFor(error),
      );
      succeeded = false;
    }
    if (_disposed) return false;

    // Der wartende Eintrag wird über seine ID durch Antwort oder Fehler ersetzt.
    // So bleibt die Frage an derselben Stelle im sichtbaren Verlauf.
    _exchanges = List<ChatExchange>.unmodifiable([
      for (final exchange in _exchanges)
        exchange.id == pending.id ? completed : exchange,
    ]);
    _isSending = false;
    // Listener dürfen hier bereits die nächste Anfrage starten.
    // Nach dieser Meldung darf kein finally deren neue Sperre zurücksetzen.
    notifyListeners();
    return succeeded && !_disposed;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _isSending = false;
    // Die API und ihr HTTP-Client gehören dem aufrufenden Objekt.
    super.dispose();
  }
}

ChatFailure _failureFor(Object error) {
  if (error is ChatApiException) {
    return ChatFailure(
      kind: ChatFailureKind.http,
      message: error.message,
      statusCode: error.statusCode,
      code: error.code,
    );
  }
  if (error is ChatConnectionException) {
    return ChatFailure(
      kind: ChatFailureKind.connection,
      message: error.message,
    );
  }
  if (error is ApiTimeoutException) {
    return ChatFailure(kind: ChatFailureKind.timeout, message: error.message);
  }
  if (error is FormatException) {
    return const ChatFailure(
      kind: ChatFailureKind.invalidResponse,
      message:
          'Die Antwort des Backends konnte nicht gelesen werden. Bitte versuche es erneut.',
    );
  }
  return const ChatFailure(
    kind: ChatFailureKind.unexpected,
    message:
        'Die Frage konnte gerade nicht bearbeitet werden. Bitte versuche es erneut.',
  );
}
