// Prüft das Laden und Darstellen des Silvanus-Logos samt Ersatzanzeige bei
// Assetfehlern.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/screens/recordings_screen.dart';
import 'package:frontend/services/recordings_api.dart';
import 'package:frontend/theme/silvanus_theme.dart';
import 'package:frontend/widgets/app_brand.dart';

// Kleine 4 x 2-PNG-Testdatei; das persoenliche Logo wird nicht benoetigt.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAYAAAB/qH1jAAAAEklEQVR4nGP48OHDf2TMgC4AAAWEHnmKQfeCAAAAAElFTkSuQmCC',
);

/// Ersetzt das echte Logo-Asset durch Testdaten und erfasst Zugriffe darauf.
class _LogoBundle extends CachingAssetBundle {
  final Uint8List? bytes;
  final requested = <String>[];

  // Übernimmt die Bildbytes für das simulierte Asset-Bundle des Logo-Tests.
  _LogoBundle(this.bytes);

  // Protokolliert die Bildanfrage und liefert die Testdaten für Logo oder Asset-Verzeichnis.
  @override
  Future<ByteData> load(String key) async {
    requested.add(key);
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage(<String, Object?>{})!;
    }
    if (key == AppBrand.logoAsset && bytes != null) {
      return ByteData.sublistView(bytes!);
    }
    throw FlutterError('Asset fehlt: $key');
  }
}

// Gibt der PNG-Dekodierung Zeit und aktualisiert anschließend die Logoanzeige im Test.
Future<void> _finishLogo(WidgetTester tester, _LogoBundle bundle) async {
  // Die native PNG-Dekodierung darf ausserhalb der FakeAsync-Uhr fertig werden.
  await tester.runAsync(() async {
    await precacheImage(
      AssetImage(AppBrand.logoAsset, bundle: bundle),
      tester.element(find.byType(AppBrand)),
      onError: (error, stackTrace) {},
    );
  });
  await tester.pumpAndSettle();
}

// Zeigt das App-Logo mit Theme und kontrolliertem Asset-Bundle im Widget-Test.
Future<void> _mountBrand(WidgetTester tester, _LogoBundle bundle) async {
  await tester.pumpWidget(
    DefaultAssetBundle(
      bundle: bundle,
      child: MaterialApp(
        theme: SilvanusTheme.light,
        home: const Scaffold(body: Center(child: AppBrand())),
      ),
    ),
  );
  await _finishLogo(tester, bundle);
}

// Entfernt das Widget und leert den Bildcache vor dem nächsten Testfall.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

// Die Tests prüfen das Logo mit gültigem und fehlerhaftem Bildmaterial.
// Auch beim Wechsel zur Ersatzdarstellung soll der Name für Screenreader verständlich bleiben.
void main() {
  testWidgets('laedt das eigene PNG ohne zusaetzlichen Schriftzug', (
    tester,
  ) async {
    final bundle = _LogoBundle(_png);
    try {
      await _mountBrand(tester, bundle);
      expect(bundle.requested, contains(AppBrand.logoAsset));
      expect(find.byType(RawImage), findsOneWidget);
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image, isNotNull);
      expect(raw.image!.width, 4);
      expect(raw.image!.height, 2);
      expect(find.text('Silvanus'), findsNothing);
      expect(find.byIcon(Icons.eco_outlined), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets(
    'bewahrt Seitenverhaeltnis und Originalfarben im begrenzten Kopfbereich',
    (tester) async {
      final bundle = _LogoBundle(_png);
      try {
        await _mountBrand(tester, bundle);
        expect(find.byType(Image), findsOneWidget);
        final image = tester.widget<Image>(find.byType(Image));
        expect(image.fit, BoxFit.contain);
        expect(image.alignment, Alignment.centerLeft);
        expect(image.color, isNull);
        final size = tester.getSize(find.byType(Image));
        expect(size.width, lessThanOrEqualTo(180));
        expect(size.height, lessThanOrEqualTo(48));
        expect(size.width, greaterThan(0));
        expect(size.height, greaterThan(0));
        expect(tester.takeException(), isNull);
      } finally {
        await _unmount(tester);
      }
    },
  );

  testWidgets('gibt das Wortbildlogo einmal als Silvanus-Bild aus', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final bundle = _LogoBundle(_png);
    try {
      await _mountBrand(tester, bundle);
      final accessibleLogo = find.bySemanticsLabel('Silvanus');
      expect(accessibleLogo, findsOneWidget);
      expect(
        tester.getSemantics(accessibleLogo),
        matchesSemantics(label: 'Silvanus', isImage: true),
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
    testWidgets(
      'zeigt bei ${entry.key} PNG den lesbaren Ersatz ohne unbehandelten Fehler',
      (tester) async {
        final bundle = _LogoBundle(entry.value);
        try {
          await _mountBrand(tester, bundle);
          expect(bundle.requested, contains(AppBrand.logoAsset));
          expect(find.text('Silvanus'), findsOneWidget);
          expect(find.byIcon(Icons.eco_outlined), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          await _unmount(tester);
        }
      },
    );
  }

  for (final viewport in [(1440.0, 1.0), (320.0, 1.0), (320.0, 1.6)]) {
    final (width, textScale) = viewport;
    testWidgets(
      'zeigt das Logo bei ${width.toInt()} Pixeln und Schriftfaktor $textScale oben links und bewahrt die Navigation',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var listRequests = 0;
        final unexpected = <String>[];
        final client = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/recordings') {
            listRequests++;
            return http.Response(
              jsonEncode([
                {
                  'id': 'logo-test',
                  'filename': 'test.wav',
                  'status': 'uploaded',
                },
              ]),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          unexpected.add('${request.method} ${request.url.path}');
          return http.Response('{}', 404);
        });
        final bundle = _LogoBundle(_png);
        try {
          await tester.pumpWidget(
            DefaultAssetBundle(
              bundle: bundle,
              child: MaterialApp(
                theme: SilvanusTheme.light,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(textScale)),
                  child: child!,
                ),
                home: RecordingsScreen(api: RecordingsApi(client: client)),
              ),
            ),
          );
          await _finishLogo(tester, bundle);
          expect(find.byType(AppBrand), findsOneWidget);
          expect(find.byType(RawImage), findsOneWidget);
          expect(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            isNotNull,
          );
          expect(find.text('Silvanus'), findsNothing);
          final appBarBounds = tester.getRect(find.byType(AppBar));
          final logoBounds = tester.getRect(find.byType(AppBrand));
          expect(
            logoBounds.left,
            greaterThanOrEqualTo(appBarBounds.left - 0.01),
          );
          expect(
            logoBounds.right,
            lessThanOrEqualTo(appBarBounds.right + 0.01),
          );
          expect(logoBounds.top, greaterThanOrEqualTo(appBarBounds.top - 0.01));
          expect(
            logoBounds.bottom,
            lessThanOrEqualTo(appBarBounds.bottom + 0.01),
          );
          for (final section in ['chat', 'data']) {
            final button = find.byKey(ValueKey('navigation-$section'));
            final buttonBounds = tester.getRect(button);
            expect(
              buttonBounds.left,
              greaterThanOrEqualTo(appBarBounds.left - 0.01),
            );
            expect(
              buttonBounds.right,
              lessThanOrEqualTo(appBarBounds.right + 0.01),
            );
            expect(
              buttonBounds.top,
              greaterThanOrEqualTo(appBarBounds.top - 0.01),
            );
            expect(
              buttonBounds.bottom,
              lessThanOrEqualTo(appBarBounds.bottom + 0.01),
            );
            expect(button.hitTestable(), findsOneWidget);
            await tester.tap(button);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
          expect(listRequests, 1);
          expect(unexpected, isEmpty);
        } finally {
          await _unmount(tester);
          client.close();
        }
      },
    );
  }
}
