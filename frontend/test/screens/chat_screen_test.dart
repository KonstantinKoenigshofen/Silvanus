// Prüft Frageeingabe, Beispielfragen und Darstellung von Antworten und Fehlern
// im Chat.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:frontend/models/chat_response.dart';
import 'package:frontend/screens/analysis_chat_screen.dart';
import 'package:frontend/services/chat_api.dart';
import 'package:frontend/theme/silvanus_theme.dart';

final _question = find.byKey(const ValueKey('chat-question'));
final _send = find.byKey(const ValueKey('chat-send'));

// Erzeugt eine Chatantwort mit dem für die Anzeige oder Controllerprüfung vorgegebenen Text.
ChatResponse _reply(String answer) =>
    ChatResponse.fromJson({'answer': answer, 'sources': <Object>[]});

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

/// Simuliert Chatantworten, deren Zeitpunkt und Inhalt der Widget-Test steuert.
class _Api extends ChatApi {
  final questions = <String>[];
  final replies = <Completer<ChatResponse>>[];

  // Verbindet die kontrollierbare Chat-API des Bildschirmtests mit dem Testclient.
  _Api(_Client client)
    : super(client: client, baseUrl: Uri.parse('http://testserver'));

  // Zeichnet die Frage auf und lässt den Test die Antwort oder den Fehler bestimmen.
  @override
  Future<ChatResponse> ask(String question) {
    questions.add(question);
    final reply = Completer<ChatResponse>();
    replies.add(reply);
    return reply.future;
  }
}

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

// Zeigt die Chatansicht mit der vorgesehenen API und den Testvorgaben für ihr Layout an.
Future<void> _mount(
  WidgetTester tester,
  ChatApi? api, {
  double width = 1440,
  double height = 900,
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: SilvanusTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: AnalysisChatScreen(key: const ValueKey('subject'), api: api),
      ),
    ),
  );
  await _flush(tester);
}

// Liest den aktuell sichtbaren Entwurf aus dem Fragefeld.
String _draft(WidgetTester tester) =>
    tester.widget<TextField>(_question).controller!.text;

// Tippt die angegebene Frage ein und löst ihre Übermittlung aus.
Future<void> _submit(WidgetTester tester, String question) async {
  await tester.enterText(_question, question);
  await tester.tap(_send);
  await _flush(tester);
}

// Entfernt den Chatbildschirm und räumt ausstehende Antworten und Testressourcen auf.
Future<void> _dispose(WidgetTester tester, _Api api, _Client client) async {
  await tester.pumpWidget(const SizedBox());
  for (final reply in api.replies) {
    if (!reply.isCompleted) reply.complete(_reply('Verworfene Antwort.'));
  }
  await _flush(tester);
  client.close();
}

// Die Tests bedienen den Chat über seine sichtbaren Felder und Schaltflächen.
// Eine verspätete Antwort auf eine frühere Frage darf einen neueren Entwurf nicht löschen.
void main() {
  testWidgets('öffnet den konfigurierten Chat ohne automatische Anfrage', (
    tester,
  ) async {
    final client = _Client();
    final api = _Api(client);
    try {
      await _mount(tester, api);
      expect(_question, findsOneWidget);
      expect(_send, findsOneWidget);
      expect(
        find.text('Was möchtest du über deine Aufnahmen wissen?'),
        findsOneWidget,
      );
      expect(
        find.text('Fragen zu allen Gebieten und verfügbaren Daten.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Aktuell: gespeicherte Audioanalysen. Jede Frage wird einzeln beantwortet.',
        ),
        findsOneWidget,
      );
      expect(api.questions, isEmpty);
      expect(client.sends, 0);
    } finally {
      await _dispose(tester, api, client);
    }
  });

  testWidgets('ohne API bleibt der ehrliche Platzhalter erhalten', (
    tester,
  ) async {
    await _mount(tester, null);
    expect(find.text('Der Chat ist noch nicht verfügbar.'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('eine Beispielfrage füllt nur den Entwurf', (tester) async {
    final client = _Client();
    final api = _Api(client);
    try {
      await _mount(tester, api);
      await tester.tap(find.byKey(const ValueKey('chat-example-0')));
      await _flush(tester);
      expect(_draft(tester), 'Welche Aufnahmen sind gespeichert?');
      expect(api.questions, isEmpty);
    } finally {
      await _dispose(tester, api, client);
    }
  });

  testWidgets(
    'sendet genau einmal und zeigt Frage sowie erfolgreiche Antwort',
    (tester) async {
      final client = _Client();
      final api = _Api(client);
      const question = '  Welche Vögel wurden erkannt? 🐦\n';
      const answer = 'BirdNET liefert einen Modellhinweis auf eine Amsel.';
      try {
        await _mount(tester, api);
        await _submit(tester, question);
        expect(api.questions, [question]);
        expect(find.text('Antwort wird erstellt...'), findsOneWidget);
        expect(tester.widget<FilledButton>(_send).onPressed, isNull);
        expect(tester.widget<TextField>(_question).enabled, isNot(false));
        await tester.tap(_send);
        await _flush(tester);
        expect(api.questions, [question]);

        api.replies.single.complete(_reply(answer));
        await tester.pumpAndSettle();
        expect(find.text(question), findsOneWidget);
        expect(find.text(answer), findsOneWidget);
        expect(find.text('Antwort wird erstellt...'), findsNothing);
        expect(_draft(tester), isEmpty);
        expect(tester.widget<FilledButton>(_send).onPressed, isNotNull);
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, api, client);
      }
    },
  );

  testWidgets('weist eine leere Frage lokal ab', (tester) async {
    final client = _Client();
    final api = _Api(client);
    try {
      await _mount(tester, api);
      await tester.tap(_send);
      await _flush(tester);
      expect(find.text('Bitte gib eine Frage ein.'), findsOneWidget);
      expect(api.questions, isEmpty);
    } finally {
      await _dispose(tester, api, client);
    }
  });

  testWidgets(
    'weist mehr als 4000 Codepoints ab, ohne den Entwurf abzuschneiden',
    (tester) async {
      final client = _Client();
      final api = _Api(client);
      final question = '🌳' * 4001;
      try {
        await _mount(tester, api);
        await _submit(tester, question);
        expect(_draft(tester), question);
        expect(
          find.text('Die Frage darf höchstens 4000 Zeichen enthalten.'),
          findsOneWidget,
        );
        expect(api.questions, isEmpty);
      } finally {
        await _dispose(tester, api, client);
      }
    },
  );

  testWidgets('löscht einen während des Wartens bearbeiteten Entwurf nicht', (
    tester,
  ) async {
    final client = _Client();
    final api = _Api(client);
    try {
      await _mount(tester, api);
      await _submit(tester, 'Erste Frage');
      await tester.enterText(_question, 'Nächste Frage im Entwurf');
      api.replies.single.complete(_reply('Antwort auf die erste Frage.'));
      await tester.pumpAndSettle();
      expect(_draft(tester), 'Nächste Frage im Entwurf');
      expect(api.questions, ['Erste Frage']);
    } finally {
      await _dispose(tester, api, client);
    }
  });

  testWidgets(
    'auch ein zwischenzeitlich zurückgeänderter Entwurf bleibt erhalten',
    (tester) async {
      final client = _Client();
      final api = _Api(client);
      try {
        await _mount(tester, api);
        await _submit(tester, 'Frage A');
        await tester.enterText(_question, 'Zwischenstand');
        await tester.enterText(_question, 'Frage A');
        api.replies.single.complete(_reply('Antwort A'));
        await tester.pumpAndSettle();
        expect(_draft(tester), 'Frage A');
      } finally {
        await _dispose(tester, api, client);
      }
    },
  );

  testWidgets(
    'zeigt öffentliche Fehler, bewahrt den Entwurf und erlaubt neues Senden',
    (tester) async {
      final client = _Client();
      final api = _Api(client);
      const message = 'Der Chat ist im Backend noch nicht eingerichtet.';
      try {
        await _mount(tester, api);
        await _submit(tester, 'Frage A');
        api.replies.single.completeError(
          const ChatApiException(
            statusCode: 503,
            code: 'chat_not_configured',
            message: message,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        expect(_draft(tester), 'Frage A');
        expect(tester.widget<FilledButton>(_send).onPressed, isNotNull);
        expect(api.questions, ['Frage A']);

        await tester.tap(_send);
        await _flush(tester);
        expect(api.questions, ['Frage A', 'Frage A']);
        api.replies.last.complete(_reply('Die neue Anfrage war erfolgreich.'));
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        expect(find.text('Die neue Anfrage war erfolgreich.'), findsOneWidget);
        expect(_draft(tester), isEmpty);
      } finally {
        await _dispose(tester, api, client);
      }
    },
  );

  testWidgets(
    'eine fehlgeschlagene Folgefrage entfernt frühere Antworten nicht',
    (tester) async {
      final client = _Client();
      final api = _Api(client);
      try {
        await _mount(tester, api);
        await _submit(tester, 'Frage A');
        api.replies.single.complete(_reply('Vorhandene Antwort A.'));
        await tester.pumpAndSettle();
        await _submit(tester, 'Frage B');
        api.replies.last.completeError(const ChatConnectionException());
        await tester.pumpAndSettle();
        expect(find.text('Vorhandene Antwort A.'), findsOneWidget);
        expect(
          find.text(const ChatConnectionException().message),
          findsOneWidget,
        );
        expect(api.questions, ['Frage A', 'Frage B']);
      } finally {
        await _dispose(tester, api, client);
      }
    },
  );

  testWidgets(
    'Entfernen des Screens verwirft eine späte Antwort und schließt den Client nicht',
    (tester) async {
      final client = _Client();
      final api = _Api(client);
      try {
        await _mount(tester, api);
        await _submit(tester, 'Frage A');
        await tester.pumpWidget(const SizedBox());
        api.replies.single.complete(_reply('Zu späte Antwort.'));
        await _flush(tester);
        expect(find.text('Zu späte Antwort.'), findsNothing);
        expect(client.closes, 0);
        expect(tester.takeException(), isNull);
      } finally {
        await _dispose(tester, api, client);
      }
    },
  );

  testWidgets(
    'API-Wechsel behält den Entwurf und verwirft die alte ausstehende Antwort',
    (tester) async {
      final firstClient = _Client();
      final firstApi = _Api(firstClient);
      final secondClient = _Client();
      final secondApi = _Api(secondClient);
      try {
        await _mount(tester, firstApi);
        await _submit(tester, 'Frage A');
        await _mount(tester, secondApi);
        firstApi.replies.single.complete(_reply('Antwort des alten Backends.'));
        await tester.pumpAndSettle();
        expect(_draft(tester), 'Frage A');
        expect(find.text('Antwort des alten Backends.'), findsNothing);
        expect(find.text('Antwort wird erstellt...'), findsNothing);
        expect(secondApi.questions, isEmpty);
        expect(firstClient.closes, 0);

        await tester.tap(_send);
        await _flush(tester);
        expect(secondApi.questions, ['Frage A']);
        secondApi.replies.single.complete(
          _reply('Antwort des neuen Backends.'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Antwort des neuen Backends.'), findsOneWidget);
        expect(_draft(tester), isEmpty);
      } finally {
        await _dispose(tester, firstApi, firstClient);
        await _dispose(tester, secondApi, secondClient);
      }
    },
  );

  for (final viewport in <({double width, double height, double scale})>[
    (width: 1440, height: 900, scale: 1),
    (width: 320, height: 900, scale: 1.6),
    (width: 320, height: 560, scale: 1.6),
  ]) {
    testWidgets(
      'Chat bleibt bei ${viewport.width.toInt()}×${viewport.height.toInt()} und Schriftfaktor ${viewport.scale} bedienbar',
      (tester) async {
        final client = _Client();
        final api = _Api(client);
        try {
          await _mount(
            tester,
            api,
            width: viewport.width,
            height: viewport.height,
            textScale: viewport.scale,
          );
          expect(_question.hitTestable(), findsOneWidget);
          expect(_send.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
          await _submit(tester, 'Welche gespeicherten Modellhinweise gibt es?');
          api.replies.single.complete(
            _reply('Eine längere Antwort mit lesbarem Text. ' * 12),
          );
          await tester.pumpAndSettle();
          expect(_question.hitTestable(), findsOneWidget);
          expect(_send.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          await _dispose(tester, api, client);
        }
      },
    );
  }
}
