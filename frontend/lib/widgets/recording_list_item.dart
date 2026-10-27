import 'package:flutter/material.dart';

/// Stellt eine Aufnahme dar. HTTP-Aufrufe und Timer gehören in die Datenansicht.
class RecordingListItem extends StatelessWidget {
  final Map<String, dynamic> recording;
  final bool isStartingAnalysis;
  final bool isAnalysisPending;
  final VoidCallback? onStartAnalysis;
  final VoidCallback? onReanalyze;
  final VoidCallback? onShowResults;

  const RecordingListItem({
    super.key,
    required this.recording,
    required this.isStartingAnalysis,
    required this.isAnalysisPending,
    this.onStartAnalysis,
    this.onReanalyze,
    this.onShowResults,
  });

  @override
  Widget build(BuildContext context) {
    final status = recording['status'];
    final isQueued =
        status == 'queued' || (status == 'uploaded' && isAnalysisPending);
    final statusLabel = isQueued
        ? 'Eingereiht'
        : status == 'uploaded'
        ? 'Hochgeladen'
        : status?.toString() ?? 'Unbekannter Status';
    final actions = <Widget>[
      if (status == 'uploaded' && !isQueued)
        OutlinedButton(
          onPressed: onStartAnalysis,
          child: Text(
            isStartingAnalysis ? 'Wird angefordert...' : 'Analyse starten',
          ),
        ),
      if (status == 'done' || status == 'failed') ...[
        OutlinedButton(
          onPressed: onShowResults,
          child: const Text('Ergebnisse anzeigen'),
        ),
        OutlinedButton(
          onPressed: onReanalyze,
          child: Text(
            isStartingAnalysis ? 'Wird angefordert...' : 'Erneut analysieren',
          ),
        ),
      ],
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 640;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 8,
          ),
          leading: const Icon(Icons.audiotrack),
          title: Text(recording['filename']?.toString() ?? 'Unbekannt'),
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
