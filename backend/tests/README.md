# Backend-Tests

Die Ordner richten sich nach dem hauptsächlich geprüften Baustein:

- `api/`: HTTP-Verträge, Statuscodes und Endpunkte.
- `repositories/`: Datenbankzugriffe, Migrationen und konsistente gespeicherte Zustände.
- `services/`: Analyse-, BirdNET-, Gemini- und Agentendienste sowie Lesewerkzeuge.
- `workers/`: Warteschlange, Hintergrundverarbeitung und Analyseversuche.
- `integration/`: Zusammenspiel mehrerer Bausteine, Start/Stop, Upload, Löschung und Wiederherstellung.

Ein Service-Test kann dabei beispielsweise SQLite verwenden. Die Einteilung beschreibt den geprüften Gegenstand; sie ist keine strikte Aufteilung in Unit- und Integrationstests.

`conftest.py` bleibt direkt in `tests/`. Seine automatisch verwendete Fixture stellt für jeden Test temporäre Datenbank- und Aufnahmeverzeichnisse bereit und gilt auch für die Unterordner.

Alle Befehle im Backend-Verzeichnis mit der eingerichteten Python-Umgebung ausführen:

```powershell
python -m pytest -q -rs
python -m pytest tests/api -q
python -m pytest tests/services/test_gemini_model.py -q
```

Neue Tests dem passenden Ordner zuordnen. Die bisherigen Dateinamen sind erhalten; mit der aktuellen pytest-Importweise sollen Dateinamen projektweit eindeutig bleiben. Die Tests verwenden simulierte Modellantworten und temporäre Daten.
