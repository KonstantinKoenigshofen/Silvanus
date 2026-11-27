// Stellt eine Aufnahme mit Status und verfügbaren Aktionen in der Datenansicht
// dar.

import 'package:flutter/material.dart';

import '../models/recording.dart';
import 'recordings_table_layout.dart';

/// Stellt Dateimetadaten und Aktionen dar; die Abläufe liegen im Controller.
class RecordingListItem extends StatelessWidget {
  final Recording recording;
  final bool isStartingAnalysis;
  final bool isAnalysisPending;
  final bool isDeleting;
  final VoidCallback? onDelete;
  final VoidCallback? onEditContext;
  final VoidCallback? onStartAnalysis;
  final VoidCallback? onReanalyze;
  final VoidCallback? onShowResults;

  /// Übernimmt Daten, laufende Aktionen und Bedienfunktionen für eine einzelne Aufnahmezeile.
  const RecordingListItem({
    super.key,
    required this.recording,
    required this.isStartingAnalysis,
    required this.isAnalysisPending,
    this.isDeleting = false,
    this.onDelete,
    this.onEditContext,
    this.onStartAnalysis,
    this.onReanalyze,
    this.onShowResults,
  });

  /// Formatiert den Uploadzeitpunkt der Aufnahme für die Anzeige.
  String get _uploadedAtText {
    final date = recording.uploadedAt?.toLocal();
    if (date == null) return 'Zeitpunkt unbekannt';
    // Füllt einstellige Zeit- und Datumsbestandteile für die Anzeige zweistellig auf.
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${twoDigits(date.day)}.${twoDigits(date.month)}.'
        '${date.year.toString().padLeft(4, '0')} · '
        '${twoDigits(date.hour)}:${twoDigits(date.minute)}';
  }

  /// Wählt Beschriftung, Symbol und Farbrolle für den sichtbaren Aufnahmestatus.
  ({String label, IconData icon, _StatusTone tone}) get _status {
    if (isStartingAnalysis) {
      return (
        label: 'Analyse wird angefordert',
        icon: Icons.hourglass_top,
        tone: _StatusTone.active,
      );
    }
    if (recording.status == RecordingStatus.processing) {
      return (
        label: 'In Analyse',
        icon: Icons.graphic_eq,
        tone: _StatusTone.active,
      );
    }
    if (recording.status == RecordingStatus.queued ||
        (isAnalysisPending && recording.status == RecordingStatus.uploaded)) {
      return (
        label: 'Eingereiht',
        icon: Icons.schedule_outlined,
        tone: _StatusTone.active,
      );
    }
    if (isAnalysisPending) {
      return (
        label: 'Analyse angefordert',
        icon: Icons.hourglass_empty,
        tone: _StatusTone.active,
      );
    }
    return switch (recording.status) {
      RecordingStatus.uploaded => (
        label: 'Hochgeladen',
        icon: Icons.upload_file_outlined,
        tone: _StatusTone.neutral,
      ),
      RecordingStatus.done => (
        label: 'Abgeschlossen',
        icon: Icons.check_circle_outline,
        tone: _StatusTone.complete,
      ),
      RecordingStatus.failed => (
        label: 'Fehlgeschlagen',
        icon: Icons.error_outline,
        tone: _StatusTone.failed,
      ),
      _ => (
        label: 'Unbekannter Status',
        icon: Icons.help_outline,
        tone: _StatusTone.neutral,
      ),
    };
  }

  /// Zeigt den Dateinamen und passt seine Darstellung an die verfügbare Zeilenbreite an.
  Widget _buildFilename(BuildContext context, {required bool columns}) {
    final colors = Theme.of(context).colorScheme;
    final filename = recording.filename ?? 'Unbekannt';
    return Tooltip(
      message: filename,
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primaryContainer.withAlpha(110),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(
                Icons.audio_file_outlined,
                size: 18,
                color: colors.primary,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              filename,
              maxLines: columns ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Zeichnet die Dateityp-Angabe für die Aufnahme.
  Widget _buildType(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withAlpha(90),
          border: Border.all(color: colors.outlineVariant),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(
            'WAV',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: .6,
            ),
          ),
        ),
      ),
    );
  }

  /// Zeigt die zum Aufnahmestatus passende Beschriftung und Markierung.
  Widget _buildStatus(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = _status;
    final (background, foreground) = switch (status.tone) {
      _StatusTone.active => (
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      _StatusTone.complete => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      _StatusTone.failed => (colors.errorContainer, colors.onErrorContainer),
      _StatusTone.neutral => (
        colors.surfaceContainerHighest.withAlpha(110),
        colors.onSurfaceVariant,
      ),
    };
    Widget badge = Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(status.icon, size: 12, color: foreground),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  status.label,
                  softWrap: true,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    height: 1.2,
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final rawStatus = recording.rawStatus;
    if (recording.status == RecordingStatus.unknown && rawStatus != null) {
      badge = Tooltip(message: 'Backendstatus: $rawStatus', child: badge);
    }
    return badge;
  }

  /// Zeichnet den formatierten Uploadzeitpunkt in der Aufnahmezeile.
  Widget _buildUploadTime(BuildContext context) => Text(
    _uploadedAtText,
    softWrap: true,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      fontSize: 12,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );

  /// Wählt die für diese Aufnahme zulässigen Buttons und verbindet sie mit den Bedienaktionen.
  List<Widget> _buildActions(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = recording.status;
    // Direkt nach der Startbestätigung kann die Liste kurz noch uploaded melden.
    // Die lokale Beobachtung sperrt in diesem Fenster einen weiteren Start.
    final isQueued =
        status == RecordingStatus.queued ||
        (status == RecordingStatus.uploaded && isAnalysisPending);
    final style = OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
    return [
      OutlinedButton(
        onPressed: isDeleting ? null : onEditContext,
        style: style,
        child: const Text('Aufnahmedaten'),
      ),
      if (status == RecordingStatus.uploaded && !isQueued)
        OutlinedButton(
          onPressed: isDeleting ? null : onStartAnalysis,
          style: style,
          child: Text(
            isStartingAnalysis ? 'Wird angefordert...' : 'Analyse starten',
          ),
        ),
      if (recording.isAnalysisFinished)
        OutlinedButton(
          onPressed: isDeleting ? null : onShowResults,
          style: style,
          child: const Text('Ergebnisse anzeigen'),
        ),
      if (status == RecordingStatus.failed)
        OutlinedButton(
          onPressed: isDeleting ? null : onReanalyze,
          style: style,
          child: Text(
            isStartingAnalysis ? 'Wird angefordert...' : 'Analyse wiederholen',
          ),
        ),
      OutlinedButton(
        onPressed: isDeleting ? null : onDelete,
        style: style.merge(
          OutlinedButton.styleFrom(foregroundColor: colors.error),
        ),
        child: Text(isDeleting ? 'Wird gelöscht...' : 'Löschen'),
      ),
    ];
  }

  /// Ordnet die Metadaten und Aktionen als Tabellenzeile oder kompakte Darstellung an.
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = RecordingTableLayout.useColumns(
          context,
          constraints.maxWidth,
        );
        final actions = Wrap(
          spacing: 8,
          runSpacing: 6,
          children: _buildActions(context),
        );
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: RecordingTableLayout.horizontalPadding,
            vertical: 12,
          ),
          minTileHeight: 0,
          minVerticalPadding: 0,
          title: columns
              ? RecordingColumns(
                  file: _buildFilename(context, columns: true),
                  type: _buildType(context),
                  uploaded: _buildUploadTime(context),
                  status: _buildStatus(context),
                  actions: actions,
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildFilename(context, columns: false),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _buildType(context),
                        _buildUploadTime(context),
                        _buildStatus(context),
                      ],
                    ),
                    const SizedBox(height: 8),
                    actions,
                  ],
                ),
        );
      },
    );
  }
}

/// Ordnet Aufnahmestatus einer visuellen Kategorie für die Statusanzeige zu.
enum _StatusTone { active, complete, failed, neutral }
