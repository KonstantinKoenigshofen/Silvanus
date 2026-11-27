// Prüft, wie der Client HTTP-Antworten auf eine Löschanfrage behandelt.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/services/recordings_api.dart';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object? body, int status) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json'},
);

// Der dynamische Aufruf lässt RED auch ohne die neue Methode kompilieren.
Future<void> _delete(RecordingsApi api) =>
    Future<void>.sync(() => (api as dynamic).deleteRecording('recording'));

// Vergleicht Typ, HTTP-Status und gegebenenfalls Meldung eines Löschfehlers.
bool _isDeleteError(Object? error, int status, {String? message}) {
  try {
    final dynamic value = error;
    return value.runtimeType.toString() == 'RecordingDeleteException' &&
        value.statusCode == status &&
        value.message is String &&
        (message == null || value.message == message);
  } catch (_) {
    return false;
  }
}

// Führt die Löschprüfung mit einem HTTP-Client aus, der die vorgegebene Antwort liefert.
Future<void> _withResponse(
  http.Response response,
  Future<void> Function(RecordingsApi api) check,
) async {
  var deletes = 0;
  final client = MockClient((request) async {
    expect(request.method, 'DELETE');
    expect(request.url.path, '/recordings/recording');
    deletes++;
    return response;
  });
  try {
    await check(RecordingsApi(client: client));
    expect(deletes, 1, reason: 'Ein Löschversuch sendet genau einen DELETE.');
  } finally {
    client.close();
  }
}

// Löschen kann auf dem Server gelungen sein, obwohl die Antwort ausbleibt.
// Der Test prüft deshalb auch, dass der Client einen unklaren DELETE nicht automatisch wiederholt.
void main() {
  test('akzeptiert HTTP 204 als erfolgreiches Löschen', () async {
    await _withResponse(http.Response('', 204), (api) async {
      await _delete(api);
    });
  });

  test(
    'behandelt eine bereits fehlende Aufnahme mit HTTP 404 als gelöscht',
    () async {
      await _withResponse(_json({'detail': 'Recording not found'}, 404), (
        api,
      ) async {
        await _delete(api);
      });
    },
  );

  test(
    'übernimmt bei HTTP 409 den Backenddetailtext und den Statuscode',
    () async {
      const detail =
          'Die Aufnahme wird gerade analysiert und kann nicht gelöscht werden.';
      await _withResponse(_json({'detail': detail}, 409), (api) async {
        await expectLater(
          _delete(api),
          throwsA(
            predicate<Object?>(
              (error) => _isDeleteError(error, 409, message: detail),
            ),
          ),
        );
      });
    },
  );

  test(
    'übernimmt auch bei anderen HTTP-Fehlern einen gültigen Backenddetailtext',
    () async {
      const detail =
          'Die WAV-Datei konnte vorübergehend nicht gelöscht werden.';
      await _withResponse(_json({'detail': detail}, 500), (api) async {
        await expectLater(
          _delete(api),
          throwsA(
            predicate<Object?>(
              (error) => _isDeleteError(error, 500, message: detail),
            ),
          ),
        );
      });
    },
  );

  test(
    'verwendet bei unbrauchbarem Fehlerinhalt einen verständlichen Löschhinweis',
    () async {
      for (final response in [
        http.Response('<html>Proxy error</html>', 502),
        _json({
          'detail': ['kein Text'],
        }, 400),
        _json({'detail': ''}, 403),
      ]) {
        await _withResponse(response, (api) async {
          await expectLater(
            _delete(api),
            throwsA(
              predicate<Object?>((error) {
                if (!_isDeleteError(error, response.statusCode)) return false;
                final dynamic value = error;
                final message = value.message as String;
                return message.trim().isNotEmpty &&
                    message.toLowerCase().contains('lösch') &&
                    !message.contains('<html>');
              }),
            ),
          );
        });
      }
    },
  );

  testWidgets(
    'begrenzt DELETE auf zehn Sekunden und wiederholt einen unklaren Löschversuch nicht',
    (tester) async {
      final response = Completer<http.Response>();
      var deletes = 0;
      var completed = false;
      String? requestMethod;
      Uri? requestUri;
      final client = MockClient((request) async {
        // Der Handler läuft während pump(); Flutter-expects gehören danach.
        requestMethod = request.method;
        requestUri = request.url;
        deletes++;
        return response.future;
      });
      try {
        final outcome = _delete(RecordingsApi(client: client)).then<Object?>(
          (_) {
            completed = true;
            return null;
          },
          onError: (Object error) {
            completed = true;
            return error;
          },
        );
        await tester.pump(Duration.zero);
        await tester.pump(Duration.zero);
        await tester.pump(Duration.zero);
        expect(deletes, 1);
        expect(requestMethod, 'DELETE');
        expect(requestUri?.path, '/recordings/recording');
        await tester.pump(const Duration(seconds: 9));
        expect(completed, isFalse);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(completed, isTrue);
        final error = await outcome;
        expect(error.runtimeType.toString(), 'ApiTimeoutException');
        final dynamic timeout = error;
        expect(timeout.message, contains('Zeitüberschreitung'));
        expect((timeout.message as String).toLowerCase(), contains('lösch'));
        expect(timeout.message, matches(RegExp('bereits|unklar|könnte')));
        await tester.pump(const Duration(seconds: 20));
        expect(deletes, 1);
        response.complete(http.Response('', 204));
        await tester.pump();
        expect(deletes, 1);
      } finally {
        if (!response.isCompleted) response.complete(http.Response('', 204));
        await tester.pump();
        client.close();
      }
    },
  );
}
