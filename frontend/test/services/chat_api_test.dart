// Prüft Anfrageformat, Eingabegrenzen und Fehlerbehandlung der Chat-API im
// Frontend.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/models/chat_response.dart';
import 'package:frontend/services/api_request.dart';
import 'package:frontend/services/chat_api.dart';

// Verpackt einen vorgegebenen Chattext als HTTP-Antwort des simulierten Backends.
http.Response _answer([String text = 'Es sind Aufnahmen gespeichert.']) {
  return http.Response.bytes(
    utf8.encode(jsonEncode({'answer': text, 'sources': []})),
    200,
    headers: {'content-type': 'application/json'},
  );
}

// Verbindet den zu prüfenden API-Dienst mit dem simulierten HTTP-Client.
ChatApi _api(http.Client client, {Duration? timeout}) {
  final baseUrl = Uri.parse('http://localhost:8123/unused-prefix/');
  return timeout == null
      ? ChatApi(client: client, baseUrl: baseUrl)
      : ChatApi(client: client, baseUrl: baseUrl, requestTimeout: timeout);
}

/// Erfasst den Abschluss eines Future samt Wert oder Fehler für
/// Zeitlimitprüfungen.
class _Outcome<T> {
  bool completed = false;
  T? value;
  Object? error;

  // Beobachtet den Future und merkt sich Abschluss, Wert oder Fehler für die Zeitlimitprüfung.
  _Outcome(Future<T> future) {
    unawaited(
      future.then<void>(
        (result) {
          completed = true;
          value = result;
        },
        onError: (Object failure, StackTrace stackTrace) {
          completed = true;
          error = failure;
        },
      ),
    );
  }
}

/// Macht für Zeitlimitprüfungen sichtbar, ob der gemeinsame HTTP-Client
/// geschlossen wird.
class _TrackingClient extends MockClient {
  bool isClosed = false;

  // Leitet Anfragen an den vorgegebenen Testhandler weiter und macht den Client beobachtbar.
  _TrackingClient(super.handler);

  // Vermerkt, dass der gemeinsame Client geschlossen wurde, und gibt ihn frei.
  @override
  void close() {
    isClosed = true;
    super.close();
  }
}

// Die Tests beobachten den HTTP-Aufruf an das Silvanus-Backend. In diesem
// Schritt sendet Flutter die Frage und liest Text und Quellen aus derselben Antwort.
void main() {
  test(
    'ask sendet genau einen UTF-8-POST an das konfigurierte Backend',
    () async {
      http.Request? captured;
      var requests = 0;
      final client = _TrackingClient((request) async {
        requests++;
        captured = request;
        return _answer('Für den Bach liegen Hinweise auf eine Amsel 🐦 vor.');
      });
      addTearDown(client.close);

      const question = '  Welche Vögel gibt es am Bach? 🐦\n';
      final response = await _api(client).ask(question);

      expect(response, isA<ChatResponse>());
      expect(
        response.answer,
        'Für den Bach liegen Hinweise auf eine Amsel 🐦 vor.',
      );
      expect(response.sources, isEmpty);
      expect(requests, 1);
      expect(captured!.method, 'POST');
      expect(captured!.url, Uri.parse('http://localhost:8123/chat'));
      expect(jsonDecode(utf8.decode(captured!.bodyBytes)), {
        'question': question,
      });
      expect(captured!.headers['content-type'], contains('application/json'));
      expect(captured!.headers['authorization'], isNull);
      expect(captured!.headers['x-goog-api-key'], isNull);
      expect(client.isClosed, isFalse);
    },
  );

  test('4000 Unicode-Codepoints werden wie im Backend akzeptiert', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      final question =
          (jsonDecode(utf8.decode(request.bodyBytes)) as Map)['question']
              as String;
      expect(question.runes.length, 4000);
      return _answer();
    });
    addTearDown(client.close);

    await _api(client).ask('🐦' * 4000);
    expect(requests, 1);
  });

  final invalidQuestions = <String, String>{
    'leer': '',
    'Leerzeichen': ' \n\t',
    'zu langer Text': 'x' * 4001,
    'zu viele Unicode-Codepoints': '🐦' * 4001,
  };
  for (final entry in invalidQuestions.entries) {
    test('${entry.key}: ungültige Frage erreicht das Backend nicht', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return _answer();
      });
      addTearDown(client.close);

      await expectLater(_api(client).ask(entry.value), throwsArgumentError);
      expect(requests, 0);
    });
  }

  for (final timeout in [Duration.zero, const Duration(microseconds: -1)]) {
    test(
      'Nicht positives Zeitlimit wird beim Erzeugen abgewiesen: $timeout',
      () {
        final client = MockClient((request) async => _answer());
        addTearDown(client.close);
        expect(() => _api(client, timeout: timeout), throwsArgumentError);
      },
    );
  }

  for (final entry in {
    409: 'data_changed',
    502: 'model_error',
    503: 'chat_not_configured',
    504: 'agent_timeout',
  }.entries) {
    test(
      'HTTP ${entry.key}: strukturierte Fehlermeldung bleibt erhalten',
      () async {
        var requests = 0;
        const message =
            'Die Anfrage kann gerade nicht beantwortet werden. Ändere sie bitte.';
        final client = MockClient((request) async {
          requests++;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'detail': {'code': entry.value, 'message': message},
              }),
            ),
            entry.key,
            headers: {'content-type': 'application/json'},
          );
        });
        addTearDown(client.close);

        await expectLater(
          _api(client).ask('Frage?'),
          throwsA(
            isA<ChatApiException>()
                .having((error) => error.statusCode, 'statusCode', entry.key)
                .having((error) => error.code, 'code', entry.value)
                .having((error) => error.message, 'message', message),
          ),
        );
        expect(requests, 1);
      },
    );
  }

  test(
    'FastAPI-422-Fehlerliste wird als verständlicher Fehler behandelt',
    () async {
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode({
            'detail': [
              {
                'loc': ['body', 'question'],
                'msg': 'secret-internal-detail',
                'input': 'raw-question',
              },
            ],
          }),
          422,
        ),
      );
      addTearDown(client.close);

      await expectLater(
        _api(client).ask('Frage?'),
        throwsA(
          isA<ChatApiException>()
              .having((error) => error.statusCode, 'statusCode', 422)
              .having((error) => error.code, 'code', isNull)
              .having((error) => error.message, 'message', isNotEmpty)
              .having(
                (error) => error.toString(),
                'öffentlicher Fehler',
                isNot(contains('secret-internal-detail')),
              )
              .having(
                (error) => error.toString(),
                'Rohdaten',
                isNot(contains('raw-question')),
              ),
        ),
      );
    },
  );

  final invalidErrorBodies = <String, String>{
    'HTML': '<html>secret-internal-detail</html>',
    'altes String-detail': jsonEncode({'detail': 'secret-internal-detail'}),
    'fehlender Code': jsonEncode({
      'detail': {'message': 'secret-internal-detail'},
    }),
    'falscher Code-Typ': jsonEncode({
      'detail': {'code': 7, 'message': 'secret-internal-detail'},
    }),
    'leerer Text': jsonEncode({
      'detail': {'code': 'model_error', 'message': ' \n'},
    }),
    'zu langer Text': jsonEncode({
      'detail': {
        'code': 'model_error',
        'message': 'secret-internal-detail' * 100,
      },
    }),
    'zu langer Code': jsonEncode({
      'detail': {'code': 'x' * 201, 'message': 'secret-internal-detail'},
    }),
  };
  for (final entry in invalidErrorBodies.entries) {
    test(
      '${entry.key}: Fehlerantwort fällt ohne Rohdaten auf Standardtext zurück',
      () async {
        final client = MockClient(
          (request) async => http.Response(entry.value, 502),
        );
        addTearDown(client.close);

        await expectLater(
          _api(client).ask('Frage?'),
          throwsA(
            isA<ChatApiException>()
                .having((error) => error.statusCode, 'statusCode', 502)
                .having((error) => error.code, 'code', isNull)
                .having((error) => error.message, 'message', isNotEmpty)
                .having(
                  (error) => error.toString(),
                  'öffentlicher Fehler',
                  isNot(contains('secret-internal-detail')),
                ),
          ),
        );
      },
    );
  }

  test(
    'Auch ein unbekannter HTTP-Status ergibt eine typisierte Chat-Ausnahme',
    () async {
      final client = MockClient(
        (request) async => http.Response('private-gateway-body', 418),
      );
      addTearDown(client.close);

      await expectLater(
        _api(client).ask('Frage?'),
        throwsA(
          isA<ChatApiException>()
              .having((error) => error.statusCode, 'statusCode', 418)
              .having((error) => error.code, 'code', isNull)
              .having((error) => error.message, 'message', contains('418'))
              .having(
                (error) => error.toString(),
                'Rohdaten',
                isNot(contains('private-gateway-body')),
              ),
        ),
      );
    },
  );

  final invalidSuccessBodies = <String, List<int>>{
    'ungültiges UTF-8': [0xff],
    'kein JSON': utf8.encode('<html>keine Antwort</html>'),
    'falsche JSON-Wurzel': utf8.encode('[]'),
    'ungültiges Antwortmodell': utf8.encode('{"answer":123,"sources":[]}'),
  };
  for (final entry in invalidSuccessBodies.entries) {
    test(
      '${entry.key}: HTTP 200 ergibt keine teilweise gültige Antwort',
      () async {
        final client = MockClient(
          (request) async => http.Response.bytes(entry.value, 200),
        );
        addTearDown(client.close);
        await expectLater(_api(client).ask('Frage?'), throwsFormatException);
      },
    );
  }

  test(
    'Verbindungsfehler bleiben typisiert und enthalten keine Transportdetails',
    () async {
      var requests = 0;
      final client = _TrackingClient((request) async {
        requests++;
        throw http.ClientException(
          'secret transport details /private/path',
          request.url,
        );
      });
      addTearDown(client.close);

      await expectLater(
        _api(client).ask('Frage?'),
        throwsA(
          isA<ChatConnectionException>()
              .having((error) => error.message, 'message', isNotEmpty)
              .having(
                (error) => error.toString(),
                'Transportdetails',
                isNot(contains('secret transport details')),
              )
              .having(
                (error) => error.toString(),
                'Pfad',
                isNot(contains('/private/path')),
              ),
        ),
      );
      expect(requests, 1);
      expect(client.isClosed, isFalse);
    },
  );

  testWidgets(
    '100 Sekunden Gesamtlimit, kein automatischer zweiter POST und Client bleibt nutzbar',
    (tester) async {
      final delayed = Completer<http.Response>();
      var requests = 0;
      final client = _TrackingClient((request) async {
        requests++;
        return requests == 1 ? delayed.future : _answer('Zweite Antwort.');
      });
      addTearDown(client.close);
      final api = _api(client);
      final first = _Outcome(api.ask('Erste Frage?'));

      await tester.pump();
      await tester.pump(const Duration(seconds: 99));
      expect(first.completed, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(first.completed, isTrue);
      expect(first.error, isA<ApiTimeoutException>());
      expect(requests, 1);
      expect(client.isClosed, isFalse);

      final second = _Outcome(api.ask('Zweite Frage?'));
      await tester.pump();
      expect(second.value?.answer, 'Zweite Antwort.');
      expect(requests, 2);
      delayed.complete(_answer('Verspätete erste Antwort.'));
      await tester.pump();
      expect(first.value, isNull);
      expect(first.error, isA<ApiTimeoutException>());
    },
  );

  testWidgets(
    'Dasselbe Gesamtlimit umfasst auch das vollständige Lesen der Antwort',
    (tester) async {
      final headers = Completer<http.StreamedResponse>();
      final body = StreamController<List<int>>();
      var abortRequested = false;
      var requests = 0;
      http.BaseRequest? sentRequest;
      final client = MockClient.streaming((request, requestBody) async {
        requests++;
        sentRequest = request;
        await requestBody.toBytes();
        if (request is http.Abortable) {
          request.abortTrigger?.then((_) => abortRequested = true);
        }
        return headers.future;
      });
      addTearDown(client.close);
      final result = _Outcome(_api(client).ask('Frage?'));

      await tester.pump();
      expect(sentRequest, isA<http.AbortableRequest>());
      expect(sentRequest!.followRedirects, isFalse);
      await tester.pump(const Duration(seconds: 90));
      headers.complete(http.StreamedResponse(body.stream, 200));
      await tester.pump();
      body.add(utf8.encode('{"answer":'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      expect(
        result.completed,
        isFalse,
        reason: 'Frühes Ergebnis: ${result.error}',
      );
      await tester.pump(const Duration(seconds: 1));
      expect(result.completed, isTrue);
      expect(result.error, isA<ApiTimeoutException>());
      expect(abortRequested, isTrue);
      expect(requests, 1);
      body.add(utf8.encode('"late","sources":[]}'));
      await body.close();
      await tester.pump();
      expect(result.value, isNull);
    },
  );
}
