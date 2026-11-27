// Prüft Zeitlimits bis zum vollständigen Lesen von HTTP-Antworten und die
// Wiederverwendung des Clients.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

// Die Widget-Testuhr lässt Sekunden verstreichen, ohne real zu warten.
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

// Auch nach den Antwortheadern kann der Datenstrom stehen bleiben. Deshalb
// messen die Tests die Frist bis zum vollständig eingelesenen Antwortinhalt.
void main() {
  testWidgets('Listenabruf endet nach 10 Sekunden; Client bleibt nutzbar', (
    tester,
  ) async {
    final delayed = Completer<http.Response>();
    var requests = 0;
    final client = _TrackingClient((request) async {
      requests++;
      if (requests == 1) return delayed.future;
      return http.Response('[]', 200);
    });
    addTearDown(client.close);
    final api = RecordingsApi(client: client);
    final first = _Outcome(api.getRecordings());
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(
      first.completed,
      isTrue,
      reason: 'Ein offener GET darf nicht hängen.',
    );
    expect(
      first.error.toString(),
      contains('Zeitüberschreitung beim Laden der Aufnahmen'),
    );

    expect(client.isClosed, isFalse);
    final second = _Outcome(api.getRecordings());
    await tester.pump();
    expect(second.value, isEmpty);
    expect(requests, 2);
    delayed.complete(http.Response('[{"id":"late"}]', 200));
    await tester.pump();
    expect(
      first.value,
      isNull,
      reason: 'Eine späte Antwort ersetzt den Timeout nicht.',
    );
  });

  testWidgets(
    'Analyseauftrag endet nach 10 Sekunden ohne automatischen zweiten POST',
    (tester) async {
      final delayed = Completer<http.Response>();
      var posts = 0;
      final client = MockClient((request) async {
        posts++;
        return delayed.future;
      });
      addTearDown(client.close);
      final api = AnalysisApi(
        client: client,
        baseUrl: Uri.parse('http://localhost:8000'),
      );
      final result = _Outcome(api.startAnalysis('123'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(result.completed, isTrue);
      expect(
        result.error.toString(),
        contains('Er könnte bereits angenommen worden sein'),
      );
      expect(posts, 1);
      delayed.complete(http.Response('{"analysis_attempt_id":"late"}', 202));
      await tester.pump();
      expect(result.value, isNull);
      expect(posts, 1);
    },
  );

  for (final operation in ['Liste', 'Analyseauftrag', 'Ergebnisse']) {
    testWidgets(
      '$operation: auch eine unvollständige Antwort endet nach 10 Sekunden',
      (tester) async {
        final body = StreamController<List<int>>();
        var abortRequested = false;
        final client = MockClient.streaming((request, requestBody) async {
          await requestBody.toBytes();
          if (request is http.Abortable) {
            request.abortTrigger?.then((_) => abortRequested = true);
          }
          return http.StreamedResponse(
            body.stream,
            operation == 'Analyseauftrag' ? 202 : 200,
          );
        });
        addTearDown(client.close);
        final recordings = RecordingsApi(client: client);
        final analysis = AnalysisApi(
          client: client,
          baseUrl: Uri.parse('http://localhost:8000'),
        );
        final Future<Object?> future = switch (operation) {
          'Liste' => recordings.getRecordings(),
          'Analyseauftrag' => analysis.startAnalysis('123'),
          _ => analysis.getDetections('123'),
        };
        final result = _Outcome(future);
        await tester.pump();
        body.add(utf8.encode(operation == 'Liste' ? '[' : '{'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(
          result.completed,
          isTrue,
          reason: 'HTTP-Header allein sind keine vollständige Antwort.',
        );
        expect(result.error.toString(), contains('Zeitüberschreitung'));
        expect(
          abortRequested,
          isTrue,
          reason: 'Nur diese Anfrage soll abgebrochen werden.',
        );
        body.add(utf8.encode(operation == 'Liste' ? ']' : '}'));
        await body.close();
        await tester.pump();
        expect(result.value, isNull);
      },
    );
  }

  testWidgets('Upload wartet höchstens 60 Sekunden auf die Antwortheader', (
    tester,
  ) async {
    final delayed = Completer<http.Response>();
    var posts = 0;
    final client = MockClient((request) async {
      posts++;
      return delayed.future;
    });
    addTearDown(client.close);
    final api = RecordingsApi(client: client);
    final result = _Outcome(
      api.uploadRecording(filename: 'forest.wav', bytes: [1, 2, 3]),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 59));
    expect(
      result.completed,
      isFalse,
      reason: 'Upload erhält mehr Zeit als ein Listenabruf.',
    );
    await tester.pump(const Duration(seconds: 1));
    expect(result.completed, isTrue);
    expect(
      result.error.toString(),
      contains('Die Aufnahme könnte bereits gespeichert sein'),
    );
    expect(posts, 1);
    delayed.complete(http.Response('{"id":"late"}', 201));
    await tester.pump();
    expect(result.value, isNull);
  });

  testWidgets(
    'Upload hat EIN Gesamtlimit für Senden und vollständige Antwort',
    (tester) async {
      final headers = Completer<http.StreamedResponse>();
      final body = StreamController<List<int>>();
      var abortRequested = false;
      final client = MockClient.streaming((request, requestBody) async {
        await requestBody.toBytes();
        if (request is http.Abortable) {
          request.abortTrigger?.then((_) => abortRequested = true);
        }
        return headers.future;
      });
      addTearDown(client.close);
      final api = RecordingsApi(client: client);
      final result = _Outcome(
        api.uploadRecording(filename: 'forest.wav', bytes: [1, 2, 3]),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 50));
      headers.complete(http.StreamedResponse(body.stream, 201));
      await tester.pump();
      body.add(utf8.encode('{"id":'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      expect(result.completed, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(
        result.completed,
        isTrue,
        reason: 'Antwortlesen darf keine weiteren 60 Sekunden erhalten.',
      );
      expect(
        result.error.toString(),
        contains('Zeitüberschreitung beim Upload'),
      );
      expect(abortRequested, isTrue);
      body.add(utf8.encode('"late"}'));
      await body.close();
      await tester.pump();
      expect(result.value, isNull);
    },
  );

  testWidgets('Vollständige Antwort vor dem Limit bleibt erfolgreich', (
    tester,
  ) async {
    final delayed = Completer<http.Response>();
    final client = MockClient((request) => delayed.future);
    addTearDown(client.close);
    final result = _Outcome(RecordingsApi(client: client).getRecordings());
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    delayed.complete(http.Response('[{"id":"123"}]', 200));
    await tester.pump();
    expect(result.error, isNull);
    expect(result.value?.single.id, '123');
    await tester.pump(const Duration(seconds: 2));
    expect(result.error, isNull);
  });
}
