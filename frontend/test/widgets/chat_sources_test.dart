// Prüft aufklappbare Quellenkarten und die sichtbaren Angaben der verschiedenen
// Quellentypen.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/chat_response.dart';
import 'package:frontend/theme/silvanus_theme.dart';
import 'package:frontend/widgets/chat_sources.dart';

// Erstellt eine Quellenübersicht über die für den Chat-Test gelesenen Aufnahmen.
ChatSource _overview({bool hasMore = true, int total = 7}) =>
    ChatSource.fromJson(<String, dynamic>{
      'source_id': 'S1',
      'kind': 'recording_list',
      'data': <String, dynamic>{
        'total': total,
        'limit': 2,
        'offset': total == 0 ? 0 : 1,
        'returned_count': total == 0 ? 0 : 2,
        'has_more': hasMore,
      },
    });

// Baut eine zitierbare Aufnahme mit einstellbarem Status und optionalen Trefferzählungen.
ChatSource _recording({
  String id = 'S2',
  String filename = 'Bach – Frühjahr.wav',
  String state = 'current',
  String status = 'done',
  bool counts = true,
}) => ChatSource.fromJson(<String, dynamic>{
  'source_id': id,
  'kind': 'recording',
  'data': <String, dynamic>{
    'recording_id': 'recording-ä',
    'filename': filename,
    'status': status,
    'uploaded_at': '2026-11-02T08:00:00Z',
    'last_successful_analysis_at': state == 'none'
        ? null
        : '2026-11-02T08:05:00Z',
    'results_state': state,
    if (counts) ...<String, dynamic>{
      'total_detections': 12,
      'matching_detections': 3,
      'min_confidence': 0.75,
    },
  },
});

// Erzeugt einen Beispieltreffer mit Art, Zeitfenster und Konfidenz.
ChatSource _detection({
  String id = 'S3',
  String filename = 'Bach – Frühjahr.wav',
  String species = 'Turdus merula_Common Blackbird',
  String state = 'current',
}) => ChatSource.fromJson(<String, dynamic>{
  'source_id': id,
  'kind': 'detection',
  'data': <String, dynamic>{
    'recording_id': 'recording-ä',
    'filename': filename,
    'species_name': species,
    'confidence': 0.91,
    'start_seconds': 6,
    'end_seconds': 9.5,
    'last_successful_analysis_at': '2026-11-02T08:05:00Z',
    'results_state': state,
  },
});

// Zeigt das Quellen-Widget bei der vorgegebenen Fensterbreite und Schriftgröße an.
Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  double width = 1440,
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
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
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// Öffnet die Quellenliste des ausgewählten Chat-Eintrags in der Testansicht.
Future<void> _expand(WidgetTester tester, int exchangeId) async {
  final group = find.byKey(ValueKey('chat-sources-$exchangeId'));
  expect(group, findsOneWidget);
  final title = find.descendant(
    of: group,
    matching: find.textContaining(RegExp(r'^Quellen \(')),
  );
  expect(title, findsOneWidget);
  await tester.ensureVisible(title);
  await tester.tap(title);
  await tester.pumpAndSettle();
}

// Quellenkennungen gelten innerhalb genau einer Antwort. Zwei Karten mit derselben
// Kennung müssen sich unabhängig voneinander öffnen lassen.
void main() {
  testWidgets('eine Antwort ohne Quellen zeigt keinen leeren Aufklapper', (
    tester,
  ) async {
    await _mount(tester, const ChatSources(exchangeId: 1, sources: []));

    expect(find.text('Keine Quellen verfügbar.'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Bestandsquelle beginnt geschlossen und zeigt ihren Seitenausschnitt',
    (tester) async {
      await _mount(tester, ChatSources(exchangeId: 17, sources: [_overview()]));

      expect(find.text('Quellen (1)'), findsOneWidget);
      expect(find.text('Gesamtbestand: 7 Aufnahmen'), findsNothing);
      await _expand(tester, 17);

      expect(find.textContaining('S1'), findsWidgets);
      expect(find.textContaining('Bestandsübersicht'), findsWidgets);
      expect(find.text('Gesamtbestand: 7 Aufnahmen'), findsOneWidget);
      expect(
        find.text('Gelesene Seite: 2 Aufnahmen · Offset 1'),
        findsOneWidget,
      );
      expect(find.text('Weitere Aufnahmen vorhanden'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('auch ein leerer Bestand bleibt als gelesene Quelle erkennbar', (
    tester,
  ) async {
    await _mount(
      tester,
      ChatSources(
        exchangeId: 2,
        sources: [_overview(total: 0, hasMore: false)],
      ),
    );
    await _expand(tester, 2);

    expect(find.text('Gesamtbestand: 0 Aufnahmen'), findsOneWidget);
    expect(find.text('Gelesene Seite: 0 Aufnahmen · Offset 0'), findsOneWidget);
    expect(find.text('Keine weitere Seite'), findsOneWidget);
    expect(find.text('Keine Quellen verfügbar.'), findsNothing);
  });

  testWidgets('Aufnahmequelle zeigt Metadaten und den verwendeten Filter', (
    tester,
  ) async {
    const filename = 'Bach – Frühjahr.wav';
    await _mount(
      tester,
      ChatSources(exchangeId: 3, sources: [_recording(filename: filename)]),
    );
    await _expand(tester, 3);

    expect(find.widgetWithText(SelectableText, filename), findsOneWidget);
    expect(find.textContaining('recording-ä'), findsWidgets);
    expect(find.textContaining('Upload'), findsWidgets);
    expect(find.textContaining('Analyse'), findsWidgets);
    expect(find.textContaining('2026'), findsWidgets);
    expect(find.textContaining('Abgeschlossen'), findsWidgets);
    expect(find.text('Aktuelle Ergebnisse'), findsOneWidget);
    expect(find.text('Erkennungen gesamt: 12'), findsOneWidget);
    expect(find.text('Nach Filter: 3'), findsOneWidget);
    expect(find.text('Konfidenzfilter: 75,0 %'), findsOneWidget);
  });

  testWidgets(
    'fehlender erfolgreicher Stand erfindet keine Zählungen oder Analysezeit',
    (tester) async {
      await _mount(
        tester,
        ChatSources(
          exchangeId: 4,
          sources: [
            _recording(state: 'none', status: 'uploaded', counts: false),
          ],
        ),
      );
      await _expand(tester, 4);

      expect(find.text('Keine erfolgreiche Analyse'), findsOneWidget);
      expect(find.textContaining('Erkennungen gesamt:'), findsNothing);
      expect(find.textContaining('Nach Filter:'), findsNothing);
      expect(find.textContaining('Konfidenzfilter:'), findsNothing);
      expect(find.textContaining('Analyse:'), findsNothing);
    },
  );

  testWidgets(
    'Erkennungsquelle zeigt Modellhinweis, Konfidenz und Zeitsegment',
    (tester) async {
      const filename = 'Bach – Frühjahr.wav';
      const species = 'Turdus merula_Common Blackbird';
      await _mount(tester, ChatSources(exchangeId: 5, sources: [_detection()]));
      await _expand(tester, 5);

      expect(find.textContaining('Modellhinweis'), findsWidgets);
      expect(find.widgetWithText(SelectableText, filename), findsOneWidget);
      expect(find.textContaining(species), findsWidgets);
      expect(find.textContaining('Konfidenz'), findsWidgets);
      expect(find.textContaining('91,0 %'), findsWidgets);
      expect(find.textContaining('6,0'), findsWidgets);
      expect(find.textContaining('9,5'), findsWidgets);
      expect(find.textContaining('recording-ä'), findsWidgets);
      expect(find.text('Aktuelle Ergebnisse'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ein Hinweis aus einem früheren Analyseergebnis wird so bezeichnet',
    (tester) async {
      await _mount(
        tester,
        ChatSources(exchangeId: 6, sources: [_detection(state: 'previous')]),
      );
      await _expand(tester, 6);

      expect(find.text('Frühere Ergebnisse'), findsOneWidget);
      expect(find.text('Aktuelle Ergebnisse'), findsNothing);
      expect(find.textContaining('Analyse'), findsWidgets);
      expect(find.textContaining('2026'), findsWidgets);
    },
  );

  testWidgets(
    'gleiche Quellenkennung in zwei Antworten bleibt unabhängig aufklappbar',
    (tester) async {
      await _mount(
        tester,
        Column(
          children: [
            ChatSources(
              exchangeId: 10,
              sources: [_detection(id: 'S1', filename: 'Erste Aufnahme.wav')],
            ),
            ChatSources(
              exchangeId: 11,
              sources: [_detection(id: 'S1', filename: 'Zweite Aufnahme.wav')],
            ),
          ],
        ),
      );
      await _expand(tester, 10);
      expect(find.text('Erste Aufnahme.wav'), findsOneWidget);
      expect(find.text('Zweite Aufnahme.wav'), findsNothing);
      await _expand(tester, 11);
      expect(find.text('Erste Aufnahme.wav'), findsOneWidget);
      expect(find.text('Zweite Aufnahme.wav'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [1440.0, 320.0]) {
    testWidgets(
      'lange Quelldaten bleiben bei ${width.toInt()} Pixeln ohne Überlauf lesbar',
      (tester) async {
        final filename = '${'waldgebiet_nord_' * 12}aufnahme.wav';
        final species = '${'Turdus_merula_' * 12}Common_Blackbird';
        await _mount(
          tester,
          ChatSources(
            exchangeId: 12,
            sources: [_detection(filename: filename, species: species)],
          ),
          width: width,
          textScale: width == 320 ? 1.6 : 1,
        );
        await _expand(tester, 12);

        expect(find.widgetWithText(SelectableText, filename), findsOneWidget);
        expect(find.textContaining(species), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
