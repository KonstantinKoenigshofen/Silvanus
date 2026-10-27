import 'package:flutter/material.dart';

// Herkunft des erfolgreichen Ergebnisstands, unabhängig von der Trefferzahl.
enum AnalysisResultsState { none, current, previous }

class AnalysisResultsDialog extends StatelessWidget {
  final AnalysisResultsState resultsState;
  final String? analysisStatus;
  final List<Map<String, dynamic>> detections;

  const AnalysisResultsDialog({
    super.key,
    required this.resultsState,
    required this.analysisStatus,
    required this.detections,
  });

  String get _heading => switch (resultsState) {
    AnalysisResultsState.none =>
      'Noch keine erfolgreichen Analyseergebnisse vorhanden',
    AnalysisResultsState.current => 'Aktuelle Ergebnisse',
    AnalysisResultsState.previous => 'Ergebnisse einer früheren Analyse',
  };

  IconData get _icon => switch (resultsState) {
    AnalysisResultsState.none => Icons.info_outline,
    AnalysisResultsState.current => Icons.check_circle_outline,
    AnalysisResultsState.previous => Icons.history,
  };

  String? get _statusMessage {
    if (resultsState == AnalysisResultsState.current) {
      return 'Die Analyse wurde erfolgreich abgeschlossen.';
    }
    if (resultsState != AnalysisResultsState.previous) {
      return null;
    }
    return switch (analysisStatus) {
      'queued' => 'Die neue Analyse ist eingereiht.',
      'processing' => 'Die neue Analyse läuft noch.',
      'failed' => 'Die letzte Analyse war nicht erfolgreich.',
      _ => null,
    };
  }

  Widget _buildHeader() {
    final statusMessage = _statusMessage;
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
          if (resultsState == AnalysisResultsState.previous) ...[
            const SizedBox(height: 8),
            const Text(
              'Die angezeigten Ergebnisse stammen aus einer früheren '
              'erfolgreichen Analyse.',
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDetection(Map<String, dynamic> detection) {
    final confidence = (detection['confidence'] as num).toDouble();
    final startSeconds = (detection['start_seconds'] as num).toDouble();
    final endSeconds = (detection['end_seconds'] as num).toDouble();
    final confidenceText =
        '${(confidence * 100).toStringAsFixed(2).replaceAll('.', ',')} %';
    final startText = startSeconds.toStringAsFixed(2).replaceAll('.', ',');
    final endText = endSeconds.toStringAsFixed(2).replaceAll('.', ',');

    return ListTile(
      title: Text(detection['species_name'].toString()),
      subtitle: Text('$startText–$endText s'),
      trailing: Text(
        confidenceText,
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final resultCount = detections.isEmpty ? 1 : detections.length;
    final itemCount = resultsState == AnalysisResultsState.none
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
            if (detections.isEmpty) {
              return Text(
                resultsState == AnalysisResultsState.previous
                    ? 'In der früheren Analyse wurden keine Vogelarten erkannt.'
                    : 'Keine Vogelarten erkannt',
              );
            }
            return _buildDetection(detections[index - 1]);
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
