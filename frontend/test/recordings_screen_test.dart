
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';

void main() {
  testWidgets(
    'shows recordings returned by the API',
    (WidgetTester tester) async {
      // Arrange: Simulierte API-Antwort
      final mockClient = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/recordings');

        return http.Response(
          jsonEncode([
            {
              'id': '123',
              'filename': 'forest.wav',
              'status': 'uploaded',
              'uploaded_at': '2026-10-18T12:00:00Z',
            },
          ]),
          200,
        );
      });

      addTearDown(mockClient.close);

      final api = RecordingsApi(client: mockClient);

      // Act: Bildschirm anzeigen
      await tester.pumpWidget(
        MaterialApp(
          home: RecordingsScreen(api: api),
        ),
      );

      // Asynchrone Vorgänge abschließen
      await tester.pumpAndSettle();

      // Assert: Aufnahme ist sichtbar
      expect(
        find.text('forest.wav'),
        findsOneWidget,
      );
    },
  );
}
