// Prüft, ob Entwurf, laufende Frage und Antwort beim Wechsel in den
// Datenbereich erhalten bleiben.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/chat_api.dart';
import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/theme/silvanus_theme.dart';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

// Wechselt im Test zur benannten Ansicht und verarbeitet die folgende UI-Aktualisierung.
Future<void> _select(WidgetTester tester, String section) async {
  await tester.tap(find.byKey(ValueKey('navigation-$section')));
  await _flush(tester);
}

// Baut den Bildschirm mit beiden Ansichten und dem Testclient für den Navigationswechsel auf.
Future<void> _mount(WidgetTester tester, http.Client client) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: SilvanusTheme.light,
      home: RecordingsScreen(
        api: RecordingsApi(client: client),
        chatApi: ChatApi(
          client: client,
          baseUrl: Uri.parse('http://testserver'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// Die Tests wechseln die Ansicht während bestehender Chatvorgänge. So wird
// sichtbar, ob Entwurf, ausstehende Antwort und Verlauf am Bildschirmwechsel hängen.
void main() {
  testWidgets(
    'Chat-Verdrahtung bewahrt Entwurf und Antwort über Tabwechsel ohne zusätzliche Requests',
    (tester) async {
      var lists = 0;
      final questions = <String>[];
      final unexpected = <String>[];
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          lists++;
          return _json([]);
        }
        if (request.method == 'POST' && request.url.path == '/chat') {
          questions.add(
            (jsonDecode(utf8.decode(request.bodyBytes)) as Map)['question']
                as String,
          );
          return _json({
            'answer': 'Es sind keine Aufnahmen gespeichert.',
            'sources': [],
          });
        }
        unexpected.add('${request.method} ${request.url.path}');
        return _json({}, 404);
      });
      try {
        await _mount(tester, client);
        expect(lists, 1);
        expect(questions, isEmpty);
        await _select(tester, 'chat');
        expect(questions, isEmpty);
        await tester.enterText(
          find.byKey(const ValueKey('chat-question')),
          'Mein Entwurf',
        );
        await _select(tester, 'data');
        await _select(tester, 'chat');
        final editor = tester.widget<TextField>(
          find.byKey(const ValueKey('chat-question')),
        );
        expect(editor.controller!.text, 'Mein Entwurf');
        await tester.tap(find.byKey(const ValueKey('chat-send')));
        await tester.pumpAndSettle();
        expect(questions, ['Mein Entwurf']);
        expect(
          find.text('Es sind keine Aufnahmen gespeichert.'),
          findsOneWidget,
        );

        await _select(tester, 'data');
        await _select(tester, 'chat');
        expect(
          find.text('Es sind keine Aufnahmen gespeichert.'),
          findsOneWidget,
        );
        expect(lists, 1);
        expect(questions, ['Mein Entwurf']);
        expect(unexpected, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _flush(tester);
        client.close();
      }
    },
  );

  testWidgets(
    'eine im Daten-Tab eintreffende Antwort bleibt beim Zurückkehren sichtbar',
    (tester) async {
      var lists = 0;
      var posts = 0;
      final delayed = Completer<http.Response>();
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          lists++;
          return _json([]);
        }
        if (request.method == 'POST' && request.url.path == '/chat') {
          posts++;
          return delayed.future;
        }
        return _json({}, 404);
      });
      try {
        await _mount(tester, client);
        await _select(tester, 'chat');
        await tester.enterText(
          find.byKey(const ValueKey('chat-question')),
          'Frage A',
        );
        await tester.tap(find.byKey(const ValueKey('chat-send')));
        await _flush(tester);
        expect(posts, 1);
        await _select(tester, 'data');
        delayed.complete(
          _json({'answer': 'Antwort während des Tabwechsels.', 'sources': []}),
        );
        await _flush(tester);
        await _select(tester, 'chat');
        await tester.pumpAndSettle();
        expect(find.text('Antwort während des Tabwechsels.'), findsOneWidget);
        expect(find.text('Antwort wird erstellt...'), findsNothing);
        expect(posts, 1);
        expect(lists, 1);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        if (!delayed.isCompleted) {
          delayed.complete(_json({'answer': 'Verworfen.', 'sources': []}));
        }
        await _flush(tester);
        client.close();
      }
    },
  );

  testWidgets(
    'ein echtes ChatApi-HTTP-503-Ergebnis erscheint als verständlicher UI-Fehler',
    (tester) async {
      var posts = 0;
      const message =
          'Der Chat ist noch nicht eingerichtet. Bitte die Gemini-Konfiguration im Backend prüfen.';
      final client = MockClient((request) async {
        if (request.url.path == '/recordings') return _json([]);
        if (request.method == 'POST' && request.url.path == '/chat') {
          posts++;
          return _json({
            'detail': {'code': 'chat_not_configured', 'message': message},
          }, 503);
        }
        return _json({}, 404);
      });
      try {
        await _mount(tester, client);
        await _select(tester, 'chat');
        await tester.enterText(
          find.byKey(const ValueKey('chat-question')),
          'Frage A',
        );
        await tester.tap(find.byKey(const ValueKey('chat-send')));
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('chat-question')))
              .controller!
              .text,
          'Frage A',
        );
        expect(
          tester
              .widget<FilledButton>(find.byKey(const ValueKey('chat-send')))
              .onPressed,
          isNotNull,
        );
        expect(posts, 1);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _flush(tester);
        client.close();
      }
    },
  );
}
