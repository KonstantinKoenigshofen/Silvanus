# Backend-Tests

Die Ordner richten sich nach dem hauptsächlich geprüften Baustein:

- `api/`: HTTP-Verträge, Statuscodes und Endpunkte.
- `repositories/`: Datenbankzugriffe, Migrationen und konsistente gespeicherte Zustände.
- `services/`: Analyse-, BirdNET-, Gemini- und Agentendienste sowie Lesewerkzeuge.
- `workers/`: Warteschlange, Hintergrundverarbeitung und Analyseversuche.
- `integration/`: Zusammenspiel mehrerer Bausteine, Start/Stop, Upload, Löschung und Wiederherstellung.
- `setup/`: Python-Referenz, vollständige Paketlisten und importierbare Audio-Laufzeit.

Ein Service-Test kann dabei beispielsweise SQLite verwenden. Die Einteilung beschreibt den geprüften Gegenstand; sie ist keine strikte Aufteilung in Unit- und Integrationstests.

`integration/test_portable_recordings.py` prüft Uploads und den Umzug eines
vollständigen Datenordners einschließlich wartender Analysen und unterbrochener
Löschungen. `repositories/test_recording_path_migration.py` prüft die atomare,
wiederholbare Umstellung alter Dateipfade; `services/test_storage_paths.py`
prüft Konfiguration und die gemeinsame Pfadprüfung für Analyse und Löschen.

`conftest.py` bleibt direkt in `tests/`. Seine automatisch verwendete Fixture stellt für jeden Test temporäre Datenbank- und Aufnahmeverzeichnisse bereit und gilt auch für die Unterordner.

`api/test_analysis_retry_policy.py` prüft die Ablehnung neuer Analyseaufträge für
erfolgreiche Aufnahmen: über HTTP, direkt im Repository und bei einem veralteten
API-Vorababruf. Ergebnisse und Metadaten müssen unverändert bleiben. Fehlgeschlagene
Aufträge bleiben wiederholbar; Worker- und Wiederherstellungstests berücksichtigen
auch Altbestände mit Ergebnissen eines früheren Erfolgs.

Zuerst die Entwicklungsabhängigkeiten gemäß [Backend-Anleitung](../README.md)
installieren. Alle Befehle im Backend-Verzeichnis ausführen:

```powershell
.\.venv\Scripts\python.exe -m pytest tests -q -rs
.\.venv\Scripts\python.exe -m pytest tests/api -q
.\.venv\Scripts\python.exe -m pytest tests/services/test_gemini_model.py -q
.\.venv\Scripts\python.exe -B -m unittest discover -s tests/setup -v
```

Neue Tests dem passenden Ordner zuordnen. Die bisherigen Dateinamen sind erhalten; mit der aktuellen pytest-Importweise sollen Dateinamen projektweit eindeutig bleiben. Die Tests verwenden simulierte Modellantworten und temporäre Daten.
