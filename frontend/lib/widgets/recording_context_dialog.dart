// Bietet den Dialog zum Bearbeiten von Aufnahmezeit und Ort.

import 'package:flutter/material.dart';

import '../models/recording.dart';
import '../services/api_request.dart';
import '../services/recordings_api.dart';

/// Zeigt ein Formular für Aufnahmezeit und Ort einer vorhandenen Aufnahme.
class RecordingContextDialog extends StatefulWidget {
  final Recording recording;
  final Future<void> Function(Map<String, String?> changes) onSave;

  /// Übernimmt die Aufnahme und die Funktion zum Speichern ihrer geänderten Kontextdaten.
  const RecordingContextDialog({
    super.key,
    required this.recording,
    required this.onSave,
  });

  /// Erzeugt den Formularzustand für Aufnahmezeit, Ort und Rückmeldung beim Speichern.
  @override
  State<RecordingContextDialog> createState() => _RecordingContextDialogState();
}

/// Verwaltet Eingaben, Speichervorgang und Rückmeldungen des Formulars.
class _RecordingContextDialogState extends State<RecordingContextDialog> {
  late final _time = TextEditingController(
    text: widget.recording.recordedAt?.replaceFirst('T', ' '),
  );
  late final _location = TextEditingController(text: widget.recording.location);
  bool _saving = false;
  String? _error;

  /// Gibt die beiden Textcontroller des Dialogs frei.
  @override
  void dispose() {
    _time.dispose();
    _location.dispose();
    super.dispose();
  }

  /// Ermittelt geänderte Felder, übergibt sie zum Speichern und zeigt etwaige Fehler im Dialog.
  Future<void> _save() async {
    if (_saving) return;
    final time = _time.text.trim().replaceFirst(' ', 'T');
    final location = _location.text.trim();
    // Dieser Unterschied ist für PATCH wichtig. Ein geändertes, nun leeres Feld
    // wird als null gesendet. Unberührte Felder fehlen in der Anfrage.
    final changes = <String, String?>{
      if (time != (widget.recording.recordedAt ?? ''))
        'recorded_at': time.isEmpty ? null : time,
      if (location != (widget.recording.location ?? ''))
        'location': location.isEmpty ? null : location,
    };
    if (changes.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(changes);
      if (mounted) Navigator.of(context).pop(true);
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = switch (error) {
          RecordingContextException() => error.message,
          ApiTimeoutException() => error.message,
          _ =>
            'Speichern fehlgeschlagen. Bitte prüfe die Verbindung zum Backend.',
        };
      });
    }
  }

  /// Baut das Formular mit Eingabefeldern sowie Speichern- und Abbruchaktion auf.
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        constraints: const BoxConstraints(maxWidth: 520),
        title: Text(
          'Aufnahmedaten für ${widget.recording.filename ?? 'diese Aufnahme'}',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Beide Angaben sind freiwillig. Unbekannte Angaben kannst du leer lassen.',
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _time,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Aufnahmezeitpunkt',
                hintText: '2025-05-12 05:30+02:00',
                helperText:
                    'Ortszeit mit UTC-Versatz, z. B. 2025-05-12 05:30+02:00',
                helperMaxLines: 3,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _location,
              enabled: !_saving,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'Standort oder Gebiet',
              ),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Speichert …' : 'Speichern'),
          ),
        ],
      ),
    );
  }
}
