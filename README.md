# Silvanus

Silvanus ist der Prototyp eines Naturschutz-KI-Agenten. Langfristig soll er Foto-, Audio-, GIS- und weitere Umweltdaten zusammenführen und auswerten, um Naturschutzgebiete zu überwachen und ökologische Veränderungen sichtbar zu machen. Der aktuelle Prototyp konzentriert sich auf die Verwaltung und Analyse von Vogelstimmenaufnahmen mit BirdNET sowie einen KI-Chat zur Abfrage gespeicherter Analyseergebnisse.

## Tech-Stack

| Bereich | Technologien und Aufgaben |
| --- | --- |
| **Frontend** | **Flutter und Dart** für die Desktop-Oberfläche zur Verwaltung von Aufnahmen, Anzeige von Analyseergebnissen und Nutzung des Chats. |
| **Backend** | **Python und FastAPI** für die HTTP-API sowie die Steuerung von Uploads, Analysen und Datenzugriffen. |
| **Audioanalyse** | **BirdNET mit LiteRT** zur lokalen Erkennung von Vogelstimmen in WAV-Aufnahmen. |
| **KI-Agent** | **Google Gemini** mit eigener Agentenlogik in Python. Der Chat greift über begrenzte Lesewerkzeuge auf gespeicherte Analyseergebnisse zu. |
| **Datenhaltung** | **SQLite** für Aufnahmemetadaten und Erkennungsergebnisse; die Audiodateien werden separat im lokalen Dateisystem gespeichert. |
| **Hintergrundverarbeitung** | Eine **Warteschlange mit Python-Worker** verarbeitet Audioanalysen unabhängig vom jeweiligen HTTP-Aufruf. |


## Entwicklung

Die [Backend-Anleitung](backend/README.md) beschreibt die festgelegte
Python-Umgebung, vollständige Installation, Gemini-Konfiguration, Backendstart
und Tests. Für die Entwicklung aus einem frischen Checkout dort beginnen.

## Videodemo
https://github.com/user-attachments/assets/00d95e2f-8dc5-4a5e-a6b9-3f61a18b27d9




