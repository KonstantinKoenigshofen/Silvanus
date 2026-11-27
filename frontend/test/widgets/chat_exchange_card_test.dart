// Prüft die Darstellung von Chatantwort, Vergleichshinweis und Silvanus-Icon in
// der Chatkarte.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/chat_exchange.dart';
import 'package:frontend/models/chat_response.dart';
import 'package:frontend/theme/silvanus_theme.dart';
import 'package:frontend/widgets/chat_exchange_card.dart';

const _iconAsset = 'assets/branding/silvanus_icon.png';
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAEklEQVR4nGP48OHDf2TMgC4AAAWEHnmKQfeCAAAAAElFTkSuQmCC',
);

/// Liefert das simulierte Antwort-Icon und erfasst die Asset-Zugriffe der
/// Chatkarte.
class _IconBundle extends CachingAssetBundle {
  final Uint8List? bytes;
  final requested = <String>[];

  // Übernimmt die Bildbytes für das simulierte Asset-Bundle des Chat-Icons.
  _IconBundle(this.bytes);

  // Protokolliert den Asset-Zugriff und beantwortet ihn mit den Testdaten für das Chat-Icon.
  @override
  Future<ByteData> load(String key) async {
    requested.add(key);
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage(<String, Object?>{})!;
    }
    if (key == _iconAsset && bytes != null) {
      return ByteData.sublistView(bytes!);
    }
    throw FlutterError('Asset fehlt: $key');
  }
}

// Erstellt einen beantworteten Chat-Eintrag als Eingabe für die Darstellung der Karte.
ChatExchange _answered() => ChatExchange.answered(
  id: 1,
  question: 'Welche Aufnahmen sind gespeichert?',
  response: ChatResponse.fromJson(<String, dynamic>{
    'answer': 'Es sind keine Aufnahmen gespeichert.',
    'sources': <Object>[],
  }),
);

// Zeigt die Chatkarte mit kontrollierten Bilddaten für die Prüfung von Inhalt und Icon.
Future<void> _mount(
  WidgetTester tester,
  _IconBundle bundle,
  ChatExchange exchange,
) async {
  await tester.pumpWidget(
    DefaultAssetBundle(
      bundle: bundle,
      child: MaterialApp(
        theme: SilvanusTheme.light,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: ChatExchangeCard(exchange: exchange),
          ),
        ),
      ),
    ),
  );
  await tester.runAsync(() async {
    await precacheImage(
      AssetImage(_iconAsset, bundle: bundle),
      tester.element(find.byType(ChatExchangeCard)),
      onError: (error, stackTrace) {},
    );
  });
  // Auch der laufende Zustand hat einen animierten Spinner.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
}

// Entfernt das Widget und leert den Bildcache vor dem nächsten Testfall.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

// Prüft, dass die Karte das angeforderte PNG geladen hat und tatsächlich darstellt.
void _expectLoadedIcon(WidgetTester tester, _IconBundle bundle) {
  expect(bundle.requested, contains(_iconAsset));
  expect(find.byType(RawImage), findsOneWidget);
  final raw = tester.widget<RawImage>(find.byType(RawImage));
  expect(raw.image, isNotNull);
  expect(raw.image!.width, 4);
  expect(raw.image!.height, 2);
  expect(find.byIcon(Icons.eco_outlined), findsNothing);
}

// Eine Karte zeigt denselben Eintrag beim Senden, nach der Antwort oder bei
// einem Fehler. Der Vergleichshinweis gehört zu der Antwort, aus der er stammt.
void main() {
  testWidgets('zeigt den geprüften Vergleichshinweis direkt bei der Antwort', (
    tester,
  ) async {
    const note =
        'Die Konfidenzschwelle unterscheidet sich zwischen den Aufnahmen.';
    final exchange = ChatExchange.answered(
      id: 1,
      question: 'Vergleiche die Aufnahmen.',
      response: ChatResponse.fromJson({
        'answer': 'Ergebnisse aus zwei Aufnahmen.',
        'sources': [],
        'comparison_note': note,
      }),
    );
    try {
      await _mount(tester, _IconBundle(_png), exchange);
      expect(find.text(note), findsOneWidget);
    } finally {
      await _unmount(tester);
    }
  });
  testWidgets('zeigt das eigene PNG neben Name, Antwort und Quellenhinweis', (
    tester,
  ) async {
    final bundle = _IconBundle(_png);
    try {
      await _mount(tester, bundle, _answered());
      _expectLoadedIcon(tester, bundle);
      expect(find.text('Silvanus'), findsOneWidget);
      expect(find.text('Welche Aufnahmen sind gespeichert?'), findsOneWidget);
      expect(find.text('Es sind keine Aufnahmen gespeichert.'), findsOneWidget);
      expect(find.text('Keine Quellen verfügbar.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets('passt das Bild ohne Zuschneiden oder Farbfilter in 32 Pixel', (
    tester,
  ) async {
    final bundle = _IconBundle(_png);
    try {
      await _mount(tester, bundle, _answered());
      _expectLoadedIcon(tester, bundle);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.fit, BoxFit.contain);
      expect(image.color, isNull);
      expect(tester.getSize(find.byType(Image)), const Size(32, 32));
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets('belaesst Silvanus als Namen und behandelt das Icon dekorativ', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final bundle = _IconBundle(_png);
    try {
      await _mount(tester, bundle, _answered());
      _expectLoadedIcon(tester, bundle);
      // Card fasst mehrere Texte zu einem Semantikknoten zusammen.
      final spokenLabel = tester
          .getSemantics(find.text('Silvanus'))
          .getSemanticsData()
          .label;
      expect(RegExp('Silvanus').allMatches(spokenLabel).length, 1);
      expect(
        tester.widget<Image>(find.byType(Image)).excludeFromSemantics,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester);
      semantics.dispose();
    }
  });

  for (final entry in <String, Uint8List?>{
    'fehlendem': null,
    'beschaedigtem': Uint8List.fromList([1, 2, 3, 4]),
  }.entries) {
    testWidgets('zeigt bei ${entry.key} PNG das Blatt als Ersatz', (
      tester,
    ) async {
      final bundle = _IconBundle(entry.value);
      try {
        await _mount(tester, bundle, _answered());
        expect(find.byIcon(Icons.eco_outlined), findsOneWidget);
        expect(
          tester.getSize(find.byIcon(Icons.eco_outlined)),
          const Size(32, 32),
        );
        expect(find.text('Silvanus'), findsOneWidget);
        expect(
          find.text('Es sind keine Aufnahmen gespeichert.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await _unmount(tester);
      }
    });
  }

  testWidgets('zeigt das eigene Icon auch waehrend der Antworterstellung', (
    tester,
  ) async {
    final bundle = _IconBundle(_png);
    try {
      await _mount(
        tester,
        bundle,
        const ChatExchange.sending(
          id: 2,
          question: 'Welche Vogelarten gibt es?',
        ),
      );
      _expectLoadedIcon(tester, bundle);
      expect(find.text('Silvanus'), findsOneWidget);
      expect(find.text('Antwort wird erstellt...'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets('zeigt das eigene Icon auch bei einer fehlgeschlagenen Frage', (
    tester,
  ) async {
    final bundle = _IconBundle(_png);
    try {
      await _mount(
        tester,
        bundle,
        const ChatExchange.failed(
          id: 3,
          question: 'Welche Aufnahmen gibt es?',
          failure: ChatFailure(
            kind: ChatFailureKind.connection,
            message: 'Das Backend ist gerade nicht erreichbar.',
          ),
        ),
      );
      _expectLoadedIcon(tester, bundle);
      expect(find.text('Silvanus'), findsOneWidget);
      expect(
        find.text('Frage konnte nicht beantwortet werden'),
        findsOneWidget,
      );
      expect(
        find.text('Das Backend ist gerade nicht erreichbar.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester);
    }
  });
}
