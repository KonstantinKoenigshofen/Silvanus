// Prüft die Zuordnung von Fragen, Antworten und Fehlern im Chatverlauf des
// Controllers.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/controllers/chat_controller.dart';
import 'package:frontend/models/chat_exchange.dart';
import 'package:frontend/models/chat_response.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/chat_api.dart';

// Erzeugt eine Chatantwort mit dem für die Anzeige oder Controllerprüfung vorgegebenen Text.
ChatResponse _reply(String answer, {int total = 1}) => ChatResponse.fromJson({
  'answer': answer,
  'sources': [
    {
      'source_id': 'S1',
      'kind': 'recording_list',
      'data': {
        'total': total,
        'limit': 20,
        'offset': 0,
        'returned_count': total,
        'has_more': false,
      },
    },
  ],
});

/// Erkennt unerwartete Netzwerkaufrufe und beobachtet, wann der Testclient
/// geschlossen wird.
class _Client extends http.BaseClient {
  int sends = 0;
  int closes = 0;

  // Meldet einen unerwarteten HTTP-Aufruf, damit der Test keine echte Netzwerkverbindung
  // verwendet.
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    throw StateError('Unerwarteter echter HTTP-Aufruf');
  }

  // Zählt das Schließen des Clients, damit der Test seine Lebensdauer überprüfen kann.
  @override
  void close() {
    closes++;
    super.close();
  }
}

/// Zeichnet Fragen auf und liefert die vom jeweiligen Test freigegebenen
/// Antworten.
class _Api extends ChatApi {
  final questions = <String>[];
  final requests = <Completer<ChatResponse>>[];
  Object? synchronousError;

  // Bindet die kontrollierbaren Chatantworten an den Testclient.
  _Api(_Client client)
    : super(client: client, baseUrl: Uri.parse('http://testserver'));

  // Zeichnet die Frage auf und lässt den Test die Antwort oder den Fehler bestimmen.
  @override
  Future<ChatResponse> ask(String question) {
    questions.add(question);
    if (synchronousError != null) throw synchronousError!;
    final request = Completer<ChatResponse>();
    requests.add(request);
    return request.future;
  }
}

/// Stellt Chat-Controller und Test-API für erfolgreiche und fehlgeschlagene
/// Fragen bereit.
class _Harness {
  final client = _Client();
  late final api = _Api(client);
  late final controller = ChatController(api: api);
  bool _disposed = false;

  // Gibt den Controller genau einmal frei, auch wenn der Test ihn bereits geschlossen hat.
  void disposeController() {
    if (_disposed) return;
    _disposed = true;
    controller.dispose();
  }

  // Räumt den Testcontroller auf und schließt den dazugehörigen HTTP-Client.
  void close() {
    disposeController();
    client.close();
  }

  // Sendet eine Frage über den Controller und schließt sie mit der gewünschten Antwort ab.
  Future<bool> succeed(String question, ChatResponse response) {
    final future = controller.send(question);
    api.requests.last.complete(response);
    return future;
  }

  // Sendet eine Frage über den Controller und lässt ihre Antwort mit dem vorgegebenen Fehler
  // scheitern.
  Future<bool> fail(String question, Object error) {
    final future = controller.send(question);
    api.requests.last.completeError(error);
    return future;
  }
}

// Der Verlauf enthält bereits vor der Antwort einen wartenden Eintrag. Geprüft wird unter
// anderem, was weitere Sendewünsche während dieser Wartezeit bewirken.
void main() {
  late _Harness harness;
  late ChatController controller;

  setUp(() {
    harness = _Harness();
    controller = harness.controller;
  });

  tearDown(() => harness.close());

  test('beginnt ohne Anfrage, Verlauf oder Fehlermeldung', () {
    expect(controller.isSending, isFalse);
    expect(controller.exchanges, isEmpty);
    expect(controller.validationMessage, isNull);
    expect(harness.api.questions, isEmpty);
    expect(harness.client.sends, 0);
  });

  test(
    'sperrt synchron und ordnet Antwort und Quellen der unveränderten Frage zu',
    () async {
      final states = <ChatExchangeStatus>[];
      controller.addListener(
        () => states.add(controller.exchanges.last.status),
      );
      const question = '  Welche Vögel gibt es hier? 🐦\n';
      final future = controller.send(question);

      expect(controller.isSending, isTrue);
      expect(harness.api.questions, [question]);
      final pending = controller.exchanges.single;
      expect(pending.question, question);
      expect(pending.status, ChatExchangeStatus.sending);
      expect(pending.response, isNull);
      expect(pending.failure, isNull);

      final reply = _reply('Ein gespeicherter Modellhinweis.');
      harness.api.requests.single.complete(reply);
      expect(await future, isTrue);
      expect(controller.isSending, isFalse);
      final answered = controller.exchanges.single;
      expect(answered.id, pending.id);
      expect(answered.question, question);
      expect(answered.status, ChatExchangeStatus.answered);
      expect(answered.response, same(reply));
      expect(answered.failure, isNull);
      expect(states, [ChatExchangeStatus.sending, ChatExchangeStatus.answered]);
    },
  );

  test(
    'Quellenkennungen bleiben je Antwort getrennt und IDs je Frage eindeutig',
    () async {
      final first = _reply('Erste Antwort.', total: 1);
      final second = _reply('Zweite Antwort.', total: 2);
      expect(await harness.succeed('Frage A', first), isTrue);
      expect(await harness.succeed('Frage B', second), isTrue);

      expect(controller.exchanges.map((entry) => entry.question), [
        'Frage A',
        'Frage B',
      ]);
      expect(
        controller.exchanges.map((entry) => entry.id).toSet(),
        hasLength(2),
      );
      expect(controller.exchanges[0].response, same(first));
      expect(controller.exchanges[1].response, same(second));
      expect(first.sources.single.sourceId, 'S1');
      expect(second.sources.single.sourceId, 'S1');
      expect((first.sources.single as ChatRecordingListSource).total, 1);
      expect((second.sources.single as ChatRecordingListSource).total, 2);
    },
  );

  test(
    'Verlauf und alte Zustands-Snapshots werden nicht nachträglich verändert',
    () async {
      final empty = controller.exchanges;
      final future = controller.send('Frage A');
      final pending = controller.exchanges;
      expect(() => pending.clear(), throwsUnsupportedError);
      harness.api.requests.single.complete(_reply('Antwort A'));
      expect(await future, isTrue);
      final answered = controller.exchanges;
      expect(() => answered.clear(), throwsUnsupportedError);

      expect(await harness.succeed('Frage B', _reply('Antwort B')), isTrue);
      expect(empty, isEmpty);
      expect(pending.single.status, ChatExchangeStatus.sending);
      expect(pending.single.response, isNull);
      expect(answered, hasLength(1));
      expect(answered.single.response!.answer, 'Antwort A');
      expect(controller.exchanges, hasLength(2));
    },
  );

  test(
    'ignoriert weitere Sendewünsche bis zum Ende der laufenden Anfrage',
    () async {
      final first = controller.send('Frage A');
      final snapshot = controller.exchanges;
      expect(await controller.send('Frage B'), isFalse);
      expect(await controller.send(' '), isFalse);
      expect(controller.exchanges, same(snapshot));
      expect(controller.validationMessage, isNull);
      expect(harness.api.questions, ['Frage A']);
      harness.api.requests.single.complete(_reply('Antwort A'));
      expect(await first, isTrue);
    },
  );

  final invalidQuestions = <String, String>{
    'leer': '',
    'nur Leerzeichen': ' \n\t',
    'zu langer Text': 'x' * 4001,
    'zu viele Codepoints': '🌳' * 4001,
  };
  for (final entry in invalidQuestions.entries) {
    test(
      '${entry.key}: validiert lokal ohne Verlaufseintrag oder API-Aufruf',
      () async {
        expect(await controller.send(entry.value), isFalse);
        expect(controller.validationMessage, isNotNull);
        expect(controller.validationMessage, isNotEmpty);
        expect(controller.isSending, isFalse);
        expect(controller.exchanges, isEmpty);
        expect(harness.api.questions, isEmpty);
      },
    );
  }

  for (final question in ['?', '🌳' * 4000]) {
    test('akzeptiert ${question.runes.length} Unicode-Codepoints', () async {
      expect(await harness.succeed(question, _reply('Antwort')), isTrue);
      expect(harness.api.questions.single, question);
      expect(controller.validationMessage, isNull);
    });
  }

  test(
    'Validierung bewahrt frühere Antworten und endet bei der nächsten gültigen Anfrage',
    () async {
      final first = _reply('Vorhandene Antwort');
      expect(await harness.succeed('Vorhandene Frage', first), isTrue);
      final previous = controller.exchanges;
      expect(await controller.send(' '), isFalse);
      expect(controller.exchanges, same(previous));
      expect(controller.validationMessage, isNotNull);

      final next = controller.send('Neue Frage');
      expect(controller.validationMessage, isNull);
      expect(controller.exchanges.first.response, same(first));
      harness.api.requests.last.complete(_reply('Neue Antwort'));
      expect(await next, isTrue);
    },
  );

  test(
    'bewahrt Fehler im Verlauf und erlaubt danach ein ausdrücklich neues Senden',
    () async {
      expect(await harness.succeed('Frage A', _reply('Antwort A')), isTrue);
      expect(
        await harness.fail('Frage B', const ChatConnectionException()),
        isFalse,
      );
      expect(controller.isSending, isFalse);
      expect(harness.api.questions, ['Frage A', 'Frage B']);
      expect(controller.exchanges[0].status, ChatExchangeStatus.answered);
      expect(controller.exchanges[1].status, ChatExchangeStatus.failed);
      expect(controller.exchanges[1].response, isNull);
      expect(controller.exchanges[1].failure, isNotNull);

      expect(await harness.succeed('Frage B', _reply('Antwort B')), isTrue);
      expect(controller.exchanges, hasLength(3));
      expect(controller.exchanges[1].status, ChatExchangeStatus.failed);
      expect(controller.exchanges.last.status, ChatExchangeStatus.answered);
      expect(controller.exchanges[1].id, isNot(controller.exchanges.last.id));
      expect(harness.api.questions, ['Frage A', 'Frage B', 'Frage B']);
    },
  );

  const publicHttpMessage = 'Der Chat ist im Backend noch nicht eingerichtet.';
  const publicConnectionMessage = 'Bitte starte das Backend.';
  const publicTimeoutMessage =
      'Die Antwort braucht zu lange; kein automatischer neuer Aufruf.';
  final errors =
      <({String label, Object error, ChatFailureKind kind, String? message})>[
        (
          label: 'HTTP',
          error: const ChatApiException(
            statusCode: 503,
            code: 'chat_not_configured',
            message: publicHttpMessage,
          ),
          kind: ChatFailureKind.http,
          message: publicHttpMessage,
        ),
        (
          label: 'Verbindung',
          error: const ChatConnectionException(publicConnectionMessage),
          kind: ChatFailureKind.connection,
          message: publicConnectionMessage,
        ),
        (
          label: 'Zeitlimit',
          error: const ApiTimeoutException(publicTimeoutMessage),
          kind: ChatFailureKind.timeout,
          message: publicTimeoutMessage,
        ),
        (
          label: 'Format',
          error: const FormatException('private-json /private/path'),
          kind: ChatFailureKind.invalidResponse,
          message: null,
        ),
        (
          label: 'interner Fehler',
          error: StateError('private-json /private/path'),
          kind: ChatFailureKind.unexpected,
          message: null,
        ),
        (
          label: 'beliebiges Fehlerobjekt',
          error: Object(),
          kind: ChatFailureKind.unexpected,
          message: null,
        ),
      ];
  for (final entry in errors) {
    test(
      '${entry.label}: hält einen typisierten öffentlichen Fehler ohne Wiederholung',
      () async {
        expect(await harness.fail('Frage', entry.error), isFalse);
        final exchange = controller.exchanges.single;
        final failure = exchange.failure!;
        expect(exchange.status, ChatExchangeStatus.failed);
        expect(exchange.response, isNull);
        expect(failure.kind, entry.kind);
        expect(failure.message, isNotEmpty);
        if (entry.message != null) expect(failure.message, entry.message);
        expect(failure.message, isNot(contains('private-json')));
        expect(failure.message, isNot(contains('/private/path')));
        expect(
          failure.statusCode,
          entry.kind == ChatFailureKind.http ? 503 : isNull,
        );
        expect(
          failure.code,
          entry.kind == ChatFailureKind.http ? 'chat_not_configured' : isNull,
        );
        expect(controller.isSending, isFalse);
        await Future<void>.value();
        expect(harness.api.questions, ['Frage']);
      },
    );
  }

  test(
    'ein synchroner API-Fehler beendet ebenfalls den laufenden Zustand',
    () async {
      harness.api.synchronousError = StateError('private-json');
      expect(await controller.send('Frage'), isFalse);
      expect(controller.isSending, isFalse);
      expect(controller.exchanges.single.status, ChatExchangeStatus.failed);
      expect(
        controller.exchanges.single.failure!.kind,
        ChatFailureKind.unexpected,
      );
      harness.api.synchronousError = null;
      expect(await harness.succeed('Nächste Frage', _reply('Antwort')), isTrue);
    },
  );

  test(
    'dispose ist wiederholbar, verhindert neue Anfragen und schließt den Client nicht',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      harness.disposeController();
      controller.dispose();
      expect(await controller.send('Frage'), isFalse);
      expect(harness.api.questions, isEmpty);
      expect(harness.client.closes, 0);
      expect(notifications, 0);
    },
  );

  test(
    'ignoriert eine nach dispose eintreffende Antwort ohne Benachrichtigung',
    () async {
      var notifications = 0;
      controller.addListener(() => notifications++);
      final future = controller.send('Frage');
      final snapshot = controller.exchanges;
      final beforeDispose = notifications;
      harness.disposeController();
      harness.api.requests.single.complete(_reply('Zu spät'));

      expect(await future, isFalse);
      expect(notifications, beforeDispose);
      expect(controller.exchanges, same(snapshot));
      expect(snapshot.single.response, isNull);
      expect(harness.client.closes, 0);
    },
  );

  test('ignoriert auch einen nach dispose eintreffenden Fehler', () async {
    var notifications = 0;
    controller.addListener(() => notifications++);
    final future = controller.send('Frage');
    final snapshot = controller.exchanges;
    final beforeDispose = notifications;
    harness.disposeController();
    harness.api.requests.single.completeError(const ChatConnectionException());

    expect(await future, isFalse);
    expect(notifications, beforeDispose);
    expect(controller.exchanges, same(snapshot));
    expect(snapshot.single.failure, isNull);
  });

  test(
    'ein Listener kann während der Startmeldung keinen zweiten Aufruf auslösen',
    () async {
      Future<bool>? ignored;
      controller.addListener(() {
        if (controller.isSending) ignored ??= controller.send('Doppelklick');
      });
      final first = controller.send('Frage');
      expect(await ignored!, isFalse);
      expect(harness.api.questions, ['Frage']);
      harness.api.requests.single.complete(_reply('Antwort'));
      expect(await first, isTrue);
    },
  );

  test(
    'ein Abschlusslistener kann die nächste Anfrage starten, ohne deren Sperre zu verlieren',
    () async {
      Future<bool>? second;
      controller.addListener(() {
        if (!controller.isSending && controller.exchanges.length == 1) {
          second ??= controller.send('Frage B');
        }
      });
      final first = controller.send('Frage A');
      harness.api.requests[0].complete(_reply('Antwort A'));
      expect(await first, isTrue);
      expect(harness.api.questions, ['Frage A', 'Frage B']);
      expect(controller.isSending, isTrue);
      expect(controller.exchanges.last.status, ChatExchangeStatus.sending);
      expect(await controller.send('Frage C'), isFalse);
      harness.api.requests[1].complete(_reply('Antwort B'));
      expect(await second!, isTrue);
      expect(controller.isSending, isFalse);
      expect(controller.exchanges.map((entry) => entry.status), [
        ChatExchangeStatus.answered,
        ChatExchangeStatus.answered,
      ]);
    },
  );
}
