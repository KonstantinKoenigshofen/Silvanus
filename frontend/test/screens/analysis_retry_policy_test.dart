// Prüft, welcher Analysestart für welchen Aufnahmestatus in der Datenansicht
// angeboten wird.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/analysis_api.dart';
import 'package:frontend/services/recordings_api.dart';

// Verpackt die vorgegebenen Daten als JSON-Antwort des simulierten HTTP-Servers.
http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// Der vom Backend gemeldete Status entscheidet, welche Startaktion die
// Aufnahmezeile anbietet. Der Test setzt denselben Bildschirm mit verschiedenen Statuswerten auf.
void main() {
  for (final initial in ['uploaded', 'failed', 'done']) {
    testWidgets('$initial bietet nur den zulaessigen Analysestart an', (
      tester,
    ) async {
      var posts = 0;
      http.Request? analysisRequest;
      final client = MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/recordings') {
          return _json([
            {
              'id': 'one',
              'filename': 'one.wav',
              'status': posts == 0 ? initial : 'done',
              'current_analysis_attempt_id': null,
              'last_completed_analysis_attempt_id': posts == 0 ? 'old' : 'new',
            },
          ]);
        }
        analysisRequest = request;
        posts++;
        return _json({'analysis_attempt_id': 'new'}, 202);
      });
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: RecordingsScreen(
              api: RecordingsApi(client: client),
              analysisApi: AnalysisApi(
                client: client,
                baseUrl: Uri.parse('http://localhost:8000'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Erneut analysieren'), findsNothing);
        expect(
          find.text('Analyse starten'),
          initial == 'uploaded' ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Analyse wiederholen'),
          initial == 'failed' ? findsOneWidget : findsNothing,
        );
        if (initial != 'done') {
          final button = find.widgetWithText(
            OutlinedButton,
            initial == 'failed' ? 'Analyse wiederholen' : 'Analyse starten',
          );
          final callback = tester.widget<OutlinedButton>(button).onPressed!;
          callback();
          callback();
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          await tester.pump();
          await tester.pump();
          expect(posts, 1);
          expect(analysisRequest!.method, 'POST');
          expect(analysisRequest!.url.path, '/recordings/one/analyze');
          expect(jsonDecode(analysisRequest!.body), {
            'reanalyze': initial == 'failed',
          });
          // Ein alter gespeicherter Callback darf den erfolgreichen Stand
          // nach Aufhebung der Pending-Sperre nicht erneut analysieren.
          callback();
          await tester.pump();
          expect(posts, 1);
        }
        expect(find.text('Ergebnisse anzeigen'), findsOneWidget);
        expect(find.text('Analyse starten'), findsNothing);
        expect(find.text('Analyse wiederholen'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        client.close();
      }
    });
  }
}
