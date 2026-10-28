import 'package:flutter/material.dart';

import '../models/recording.dart';

/// Stellt eine Aufnahme dar. HTTP-Aufrufe und Timer gehören in die Datenansicht.
class RecordingListItem extends StatelessWidget {
  final Recording recording;
  final bool isStartingAnalysis;
  final bool isAnalysisPending;
  final bool isDeleting;
  final VoidCallback? onDelete;
  final VoidCallback? onStartAnalysis;
  final VoidCallback? onReanalyze;
  final VoidCallback? onShowResults;

  const RecordingListItem({
    super.key,
    required this.recording,
    required this.isStartingAnalysis,
    required this.isAnalysisPending,
    this.isDeleting = false,
    this.onDelete,
    this.onStartAnalysis,
    this.onReanalyze,
    this.onShowResults,
  });

  @override
  Widget build(BuildContext context) {
    final status = recording.status;
    final isQueued =
        status == RecordingStatus.queued ||
        (status == RecordingStatus.uploaded && isAnalysisPending);
    final statusLabel = isQueued
        ? 'Eingereiht'
        : status == RecordingStatus.uploaded
        ? 'Hochgeladen'
        : recording.rawStatus ?? 'Unbekannter Status';
    final actions = <Widget>[
      if (status == RecordingStatus.uploaded && !isQueued)
        OutlinedButton(
          onPressed: isDeleting ? null : onStartAnalysis,
          child: Text(
            isStartingAnalysis ? 'Wird angefordert...' : 'Analyse starten',
          ),
        ),
      if (recording.isAnalysisFinished) ...[
        OutlinedButton(
          onPressed: isDeleting ? null : onShowResults,
          child: const Text('Ergebnisse anzeigen'),
        ),
        OutlinedButton(
          onPressed: isDeleting ? null : onReanalyze,
          child: Text(
            isStartingAnalysis ? 'Wird angefordert...' : 'Erneut analysieren',
          ),
        ),
      ],
      OutlinedButton(
        onPressed: isDeleting ? null : onDelete,
        style: OutlinedButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.error,
        ),
        child: Text(isDeleting ? 'Wird gelöscht...' : 'Löschen'),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 1000;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 8,
          ),
          leading: const Icon(Icons.audiotrack),
          title: Text(recording.filename ?? 'Unbekannt'),
          subtitle: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(statusLabel),
                    if (actions.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: actions,
                        ),
                      ),
                  ],
                )
              : Text(statusLabel),
          trailing: compact || actions.isEmpty
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var index = 0; index < actions.length; index++) ...[
                      if (index > 0) const SizedBox(width: 8),
                      actions[index],
                    ],
                  ],
                ),
        );
      },
    );
  }
}
