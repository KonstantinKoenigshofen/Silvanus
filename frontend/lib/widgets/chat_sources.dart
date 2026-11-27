// Stellt Quellen einer Chatantwort als aufklappbare Karten dar.

import 'package:flutter/material.dart';

import '../models/analysis_results.dart';
import '../models/chat_response.dart';
import '../models/recording.dart';
import '../theme/silvanus_theme.dart';

/// Quellensnapshots einer einzelnen Antwort, unabhängig vom aktuellen Bestand.
class ChatSources extends StatelessWidget {
  final int exchangeId;
  final List<ChatSource> sources;

  /// Übernimmt die Quellen einer Antwort und die Kennung ihres Verlaufseintrags.
  const ChatSources({
    super.key,
    required this.exchangeId,
    required this.sources,
  });

  /// Baut die aufklappbare Quellenliste zu dieser Chatantwort auf.
  @override
  Widget build(BuildContext context) {
    if (sources.isEmpty) {
      return Text(
        'Keine Quellen verfügbar.',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: SilvanusTheme.muted),
      );
    }
    return ExpansionTile(
      key: ValueKey('chat-sources-$exchangeId'),
      title: Text('Quellen (${sources.length})'),
      leading: const Icon(Icons.library_books_outlined, size: 20),
      tilePadding: const EdgeInsets.symmetric(horizontal: 12),
      childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: SilvanusTheme.stone),
      ),
      collapsedShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: SilvanusTheme.stone),
      ),
      children: [
        for (final source in sources)
          _SourceCard(
            key: ValueKey('chat-source-$exchangeId-${source.sourceId}'),
            source: source,
          ),
      ],
    );
  }
}

/// Rendert die Angaben zu genau einer Quelle entsprechend ihrem Typ.
class _SourceCard extends StatelessWidget {
  final ChatSource source;

  /// Übernimmt den Beleg, dessen Einzelheiten die Karte darstellen soll.
  const _SourceCard({super.key, required this.source});

  /// Zeichnet die Quellenkarte mit der Beschriftung und den Angaben ihrer Quellenart.
  @override
  Widget build(BuildContext context) {
    final label = switch (source.kind) {
      ChatSourceKind.recordingList => 'Bestandsübersicht',
      ChatSourceKind.recording => 'Aufnahme',
      ChatSourceKind.detection => 'Modellhinweis',
    };
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SilvanusTheme.canvas,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${source.sourceId} · $label',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 10),
          ..._details(context),
        ],
      ),
    );
  }

  // Die Quelle bringt ihre Daten aus der ursprünglichen Antwort mit. Zum Aufklappen
  // braucht die Karte die Aufnahme deshalb nicht erneut vom Backend zu laden.
  List<Widget> _details(BuildContext context) {
    final value = source;
    if (value is ChatRecordingListSource) {
      return [
        _line('Gesamtbestand: ${value.total} Aufnahmen'),
        _line(
          'Gelesene Seite: ${value.returnedCount} Aufnahmen · Offset ${value.offset}',
        ),
        _line('Seitengröße: ${value.limit}'),
        _line(
          value.hasMore ? 'Weitere Aufnahmen vorhanden' : 'Keine weitere Seite',
        ),
      ];
    }
    if (value is ChatRecordingSource) {
      final counts = value.detectionCounts;
      return [
        _filename(context, value.filename),
        _line('Aufnahme-ID: ${value.recordingId}'),
        _line('Status: ${_status(value)}'),
        _line('Upload: ${_date(value.uploadedAt)}'),
        if (value.lastSuccessfulAnalysisAt != null)
          _line('Analyse: ${_date(value.lastSuccessfulAnalysisAt!)}'),
        _state(value.resultsState),
        if (counts != null) ...[
          const SizedBox(height: 6),
          _line('Erkennungen gesamt: ${counts.totalDetections}'),
          _line('Nach Filter: ${counts.matchingDetections}'),
          _line('Konfidenzfilter: ${_decimal(counts.minConfidence * 100)} %'),
        ],
      ];
    }
    final detection = value as ChatDetectionSource;
    return [
      _filename(context, detection.filename),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: SelectableText(
          detection.speciesName,
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
      _line('Aufnahme-ID: ${detection.recordingId}'),
      _line(
        'Zeitsegment: ${_decimal(detection.startSeconds)}–${_decimal(detection.endSeconds)} s',
      ),
      _line('Konfidenz: ${_decimal(detection.confidence * 100)} %'),
      _line('Analyse: ${_date(detection.lastSuccessfulAnalysisAt)}'),
      _state(detection.resultsState),
      const SizedBox(height: 6),
      Text(
        'BirdNET-Konfidenz ist ein Modellscore, kein bestätigter Artnachweis.',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: SilvanusTheme.muted),
      ),
    ];
  }
}

/// Stellt den Dateinamen als auswählbaren Text innerhalb der Quelle dar.
Widget _filename(BuildContext context, String filename) => Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: SelectableText(
    filename,
    style: Theme.of(context).textTheme.titleSmall,
  ),
);

/// Setzt eine einzelne Textzeile mit Abstand zu den weiteren Quellenangaben.
Widget _line(String text) =>
    Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(text));

/// Beschriftet den Ergebnisstand einer Quelle als aktuell, früher oder noch fehlend.
Widget _state(AnalysisResultsState state) => Padding(
  padding: const EdgeInsets.only(top: 4),
  child: Text(switch (state) {
    AnalysisResultsState.none => 'Keine erfolgreiche Analyse',
    AnalysisResultsState.current => 'Aktuelle Ergebnisse',
    AnalysisResultsState.previous => 'Frühere Ergebnisse',
  }, style: const TextStyle(fontWeight: FontWeight.w600)),
);

/// Übersetzt den Aufnahmestatus in die Beschriftung der Quellenkarte.
String _status(ChatRecordingSource source) => switch (source.status) {
  RecordingStatus.uploaded => 'Hochgeladen',
  RecordingStatus.queued => 'Eingereiht',
  RecordingStatus.processing => 'In Analyse',
  RecordingStatus.done => 'Abgeschlossen',
  RecordingStatus.failed => 'Fehlgeschlagen',
  RecordingStatus.unknown => 'Unbekannt (${source.rawStatus})',
};

/// Formatiert einen Zahlenwert mit einer Nachkommastelle und deutschem Dezimaltrennzeichen.
String _decimal(double value) => value.toStringAsFixed(1).replaceAll('.', ',');

/// Formatiert den Zeitpunkt in der Ortszeit des Geräts für die Quellenanzeige.
String _date(DateTime value) {
  final local = value.toLocal();
  /// Füllt einstellige Datums- und Uhrzeitbestandteile mit einer führenden Null auf.
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(local.day)}.${two(local.month)}.${local.year} '
      '${two(local.hour)}:${two(local.minute)} (lokal)';
}
