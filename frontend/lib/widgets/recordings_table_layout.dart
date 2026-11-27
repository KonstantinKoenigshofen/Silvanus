// Hält Kopfzeile und Datenzeilen der Aufnahmentabelle im selben Spaltenraster.

import 'package:flutter/material.dart';

/// Kopfzeile und Datenzeilen verwenden dieselbe verfügbare Breite und Geometrie.
class RecordingTableLayout {
  /// Bündelt die gemeinsam genutzten Spaltenmaße und Layoutregeln auf Klassenebene.
  RecordingTableLayout._();

  static const double horizontalPadding = 20;
  static const double typeWidth = 80;
  static const double uploadedWidth = 170;
  static const double statusWidth = 180;
  static const double actionsWidth = 440;
  static const double gap = 16;

  // Bei schmalem Fenster oder größerer Schrift wechselt die Liste zur kompakten
  // Ansicht, damit Dateiname und Bedienknöpfe weiterhin Platz haben.
  static bool useColumns(BuildContext context, double width) =>
      width >= 1200 && MediaQuery.textScalerOf(context).scale(14) <= 18;
}

/// Richtet die fünf Zellen einer Zeile an den gemeinsamen Spaltenbreiten aus.
class RecordingColumns extends StatelessWidget {
  final Widget file;
  final Widget type;
  final Widget uploaded;
  final Widget status;
  final Widget actions;

  /// Übernimmt die fünf Inhalte, die unter den jeweiligen Tabellenüberschriften erscheinen.
  const RecordingColumns({
    super.key,
    required this.file,
    required this.type,
    required this.uploaded,
    required this.status,
    required this.actions,
  });

  /// Ordnet die Inhalte in den für Kopf und Zeilen gemeinsam festgelegten Spalten an.
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Expanded(child: file),
      const SizedBox(width: RecordingTableLayout.gap),
      SizedBox(width: RecordingTableLayout.typeWidth, child: type),
      const SizedBox(width: RecordingTableLayout.gap),
      SizedBox(width: RecordingTableLayout.uploadedWidth, child: uploaded),
      const SizedBox(width: RecordingTableLayout.gap),
      SizedBox(width: RecordingTableLayout.statusWidth, child: status),
      const SizedBox(width: RecordingTableLayout.gap),
      SizedBox(width: RecordingTableLayout.actionsWidth, child: actions),
    ],
  );
}

/// Zeigt die Spaltenüberschriften im selben Raster wie die Aufnahmen.
class RecordingTableHeader extends StatelessWidget {
  /// Erstellt die Kopfzeile der Aufnahmentabelle.
  const RecordingTableHeader({super.key});

  /// Zeichnet die Spaltenüberschriften über der ausgerichteten Aufnahmenliste.
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest.withAlpha(90),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: RecordingTableLayout.horizontalPadding,
          vertical: 14,
        ),
        child: DefaultTextStyle(
          style: theme.textTheme.labelMedium!.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
          child: const RecordingColumns(
            file: Text('Datei'),
            type: Text('Typ'),
            uploaded: Text('Hochgeladen'),
            status: Text('Analysestatus'),
            actions: Text('Aktionen'),
          ),
        ),
      ),
    );
  }
}
