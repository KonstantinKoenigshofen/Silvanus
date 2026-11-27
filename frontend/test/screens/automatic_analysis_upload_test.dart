// Prüft, wie die Datenansicht eine beim Upload automatisch eingereihte Analyse
// übernimmt.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body), status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

// Baut die Aufnahmeansicht mit kontrollierter Dateiauswahl und simuliertem Backend auf.
Future<void> _showScreen(WidgetTester tester, http.Client client) async {
  await tester.pumpWidget(MaterialApp(
    home: RecordingsScreen(
      api: RecordingsApi(client: client),
      analysisApi: AnalysisApi(
        client: client, baseUrl: Uri.parse('http://127.0.0.1:8000'),
      ),
      pickAudioFile: () async => (
        filename: 'forest.wav', bytes: utf8.encode('TEST_AUDIO_CONTENT'),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

// Lässt Flutter anstehende Widget-Aktualisierungen und asynchrone Rückmeldungen verarbeiten.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

// Die Uploadantwort kann schon einen Analyseversuch bestätigen. Die Ansicht
// soll dessen Stand verfolgen, ohne ihn durch einen weiteren POST erneut zu starten.
void main() {
  testWidgets('beobachtet die beim Upload eingereihte Analyse ohne zweiten POST',
      (tester) async {
    var uploaded = false;
    var uploads = 0;
    var analysisPosts = 0;
    var listRequests = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.path == '/recordings') {
        uploads++;
        uploaded = true;
        return _json({
          'id': '123', 'status': 'uploaded',
          'analysis_status': 'queued', 'analysis_attempt_id': 'upload-attempt',
        }, 201);
      }
      if (request.method == 'POST' && request.url.path.endsWith('/analyze')) {
        analysisPosts++;
        return _json({'analysis_attempt_id': 'unexpected-attempt'}, 202);
      }
      if (request.method == 'GET' && request.url.path == '/recordings') {
        listRequests++;
        final done = listRequests >= 5;
        return _json(uploaded ? [{
          'id': '123', 'filename': 'forest.wav',
          'status': done ? 'done' : 'uploaded',
          'last_completed_analysis_attempt_id': done ? 'upload-attempt' : null,
        }] : [], 200);
      }
      return http.Response('Not found', 404);
    });
    try {
      await _showScreen(tester, client);
      await tester.tap(find.text('Aufnahme hochladen'));
      await _flush(tester);
      expect(uploads, 1);
      expect(analysisPosts, 0);
      expect(find.text('forest.wav'), findsOneWidget);
      expect(find.text('Eingereiht'), findsOneWidget);
      expect(find.text('Analyse starten'), findsNothing);
      expect(listRequests, 2);

      for (var poll = 0; poll < 2; poll++) {
        await tester.pump(const Duration(seconds: 2));
        await _flush(tester);
        expect(find.text('Eingereiht'), findsOneWidget);
        expect(find.text('Analyse starten'), findsNothing);
      }
      await tester.pump(const Duration(seconds: 2));
      await _flush(tester);
      expect(listRequests, 5);
      expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
      expect(find.text('Erneut analysieren'), findsNothing);
      expect(find.text('Analyse wiederholen'), findsNothing);
      expect(find.text('Eingereiht'), findsNothing);
      final requestsWhenDone = listRequests;
      await tester.pump(const Duration(seconds: 6));
      await _flush(tester);
      expect(listRequests, requestsWhenDone);
      expect(uploads, 1);
      expect(analysisPosts, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      client.close();
    }
  });

  testWidgets('meldet gespeicherten Upload bei Queuefehler und erlaubt Wiederholung',
      (tester) async {
    var uploaded = false;
    var uploads = 0;
    var analysisPosts = 0;
    var listRequests = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.path == '/recordings') {
        uploads++;
        uploaded = true;
        return _json({
          'id': '123', 'status': 'uploaded', 'analysis_status': 'not_queued',
          'analysis_attempt_id': null, 'analysis_error': 'Queue unavailable',
        }, 201);
      }
      if (request.method == 'POST' && request.url.path == '/recordings/123/analyze') {
        analysisPosts++;
        expect(jsonDecode(request.body), {'reanalyze': false});
        return _json({'analysis_attempt_id': 'retry-attempt'}, 202);
      }
      if (request.method == 'GET' && request.url.path == '/recordings') {
        listRequests++;
        return _json(uploaded ? [{
          'id': '123', 'filename': 'forest.wav', 'status': 'uploaded',
        }] : [], 200);
      }
      return http.Response('Not found', 404);
    });
    try {
      await _showScreen(tester, client);
      await tester.tap(find.text('Aufnahme hochladen'));
      await _flush(tester);
      expect(uploads, 1);
      expect(analysisPosts, 0);
      expect(find.text('forest.wav'), findsOneWidget);
      expect(find.text(
        'Aufnahme gespeichert. Die Analyse konnte nicht '
        'eingereiht werden. Bitte später erneut starten.',
      ), findsOneWidget);
      expect(find.text('Upload fehlgeschlagen.'), findsNothing);
      expect(find.text('Eingereiht'), findsNothing);
      final retry = find.widgetWithText(OutlinedButton, 'Analyse starten');
      expect(tester.widget<OutlinedButton>(retry).onPressed, isNotNull);
      final requestsAfterUpload = listRequests;
      await tester.pump(const Duration(seconds: 6));
      await _flush(tester);
      expect(listRequests, requestsAfterUpload);
      expect(analysisPosts, 0);

      await tester.tap(retry);
      await _flush(tester);
      expect(analysisPosts, 1);
      expect(uploads, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      client.close();
    }
  });
}
