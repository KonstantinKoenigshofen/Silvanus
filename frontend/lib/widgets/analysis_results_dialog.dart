// Zeigt den gespeicherten Ergebnisstand einer Aufnahme mit Herkunft und
// gegebenenfalls Treffern.

import 'package:flutter/material.dart';

import '../models/analysis_results.dart';
import '../models/recording.dart';

// Bestehende Imports des Zustands über den Dialog bleiben gültig.
export '../models/analysis_results.dart' show AnalysisResultsState;

/// Zeigt den übergebenen Analysestand, die Modellangaben und die einzelnen
/// Treffer.
class AnalysisResultsDialog extends StatelessWidget {
  final AnalysisResults results;

  /// Übernimmt den gelesenen Ergebnisstand für die Anzeige im Dialog.
  const AnalysisResultsDialog({super.key, required this.results});

  /// Wählt die Überschrift für fehlende, aktuelle oder frühere Analyseergebnisse.
  String get _heading => switch (results.resultsState) {
    AnalysisResultsState.none =>
      'Noch keine erfolgreichen Analyseergebnisse vorhanden',
    AnalysisResultsState.current => 'Aktuelle Ergebnisse',
    AnalysisResultsState.previous => 'Ergebnisse einer früheren Analyse',
  };

  /// Wählt das Symbol, das den Ergebniszustand kennzeichnet.
  IconData get _icon => switch (results.resultsState) {
    AnalysisResultsState.none => Icons.info_outline,
    AnalysisResultsState.current => Icons.check_circle_outline,
    AnalysisResultsState.previous => Icons.history,
  };

  // Der aktuelle Auftragsstatus und die angezeigten Treffer können zu verschiedenen
  // Versuchen gehören. Bei previous erklärt der Hinweis, was mit dem neueren Versuch geschieht.
  String? get _statusMessage {
    if (results.resultsState == AnalysisResultsState.current) {
      return 'Die Analyse wurde erfolgreich abgeschlossen.';
    }
    if (results.resultsState != AnalysisResultsState.previous) {
      return null;
    }
    return switch (results.status) {
      RecordingStatus.queued => 'Die neue Analyse ist eingereiht.',
      RecordingStatus.processing => 'Die neue Analyse läuft noch.',
      RecordingStatus.failed => 'Die letzte Analyse war nicht erfolgreich.',
      _ => null,
    };
  }

  /// Formatiert eine Konfidenz als Prozentzahl mit deutschem Dezimaltrennzeichen.
  String _percent(double value) => (value * 100)
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'\.?0+$'), '')
      .replaceAll('.', ',');

  /// Baut den Dialogkopf mit Ergebnisstatus und vorhandenen Modellangaben.
  Widget _buildHeader() {
    final statusMessage = _statusMessage;
    final provenance = results.provenance;
    final threshold = provenance?.confidenceThreshold;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(_icon),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _heading,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          if (statusMessage != null) ...[
            const SizedBox(height: 8),
            Text(statusMessage),
          ],
          if (results.resultsState == AnalysisResultsState.previous) ...[
            const SizedBox(height: 8),
            const Text(
              'Die angezeigten Ergebnisse stammen aus einer früheren '
              'erfolgreichen Analyse.',
            ),
          ],
          if (results.resultsState != AnalysisResultsState.none) ...[
            const SizedBox(height: 8),
            Text(
              provenance == null
                  ? 'Analyseherkunft nicht erfasst'
                  : '${provenance.modelId} · ${provenance.modelVersion}',
            ),
            if (threshold != null)
              Text('Konfidenzschwelle ${_percent(threshold)} %'),
          ],
        ],
      ),
    );
  }

  /// Stellt Art, Zeitfenster und Konfidenz eines einzelnen Treffers dar.
  Widget _buildDetection(AudioDetection detection) {
    final confidence = detection.confidence;
    final startSeconds = detection.startSeconds;
    final endSeconds = detection.endSeconds;
    final confidenceText =
        '${(confidence * 100).toStringAsFixed(2).replaceAll('.', ',')} %';
    final startText = startSeconds.toStringAsFixed(2).replaceAll('.', ',');
    final endText = endSeconds.toStringAsFixed(2).replaceAll('.', ',');

    return ListTile(
      title: Text(detection.speciesName),
      subtitle: Text('$startText–$endText s'),
      trailing: Text(
        confidenceText,
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
    );
  }

  /// Setzt den Dialog aus Zusammenfassung, Treffern und Schließen-Aktion zusammen.
  @override
  Widget build(BuildContext context) {
    final resultCount = results.detections.isEmpty
        ? 1
        : results.detections.length;
    final itemCount = results.resultsState == AnalysisResultsState.none
        ? 1
        : resultCount + 1;

    return AlertDialog(
      title: const Text('Analyseergebnisse'),
      content: SizedBox(
        width: 500,
        height: 300,
        // Hinweis und Treffer teilen sich eine Scrollfläche.
        child: ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: itemCount,
          itemBuilder: (context, index) {
            if (index == 0) {
              return _buildHeader();
            }
            if (results.detections.isEmpty) {
              return Text(
                results.resultsState == AnalysisResultsState.previous
                    ? 'In der früheren Analyse wurden keine Vogelarten erkannt.'
                    : 'Keine Vogelarten erkannt',
              );
            }
            return _buildDetection(results.detections[index - 1]);
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Schließen'),
        ),
      ],
    );
  }
}
