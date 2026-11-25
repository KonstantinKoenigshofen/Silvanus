# Backend einrichten und starten

## Referenzumgebung

Diese Installation bildet die bisher funktionierende Umgebung nach:

- Windows x86-64 (64 Bit)
- CPython **3.12.6**, festgehalten in `.python-version`
- pip **24.2**, mit dieser Python-Version über `venv` bereitgestellt

Die Dateien sind für diese Plattform festgeschrieben; andere Python-Versionen
und Betriebssysteme sind damit noch nicht verifiziert. Die Referenzversion ist
keine automatische Update-Empfehlung. Python- und Paketupdates werden gesondert
in einer frischen Umgebung geprüft.

`requirements.txt` enthält die Laufzeit einschließlich indirekter Abhängigkeiten.
`requirements-dev.txt` ergänzt die Testwerkzeuge. Alle Paketversionen sind exakt
festgelegt, entsprechend dem [pip-Verfahren für wiederholbare Installationen](https://pip.pypa.io/en/stable/topics/repeatable-installs/).
Es werden weiterhin die Paketquellen benötigt; dies ist kein Offline-Archiv und
keine Sicherung der BirdNET-Modellgewichte oder der lokalen Anwendungsdaten.

## Installation aus einem frischen Checkout

Alle folgenden PowerShell-Befehle im Ordner `backend` ausführen. CPython 3.12.6
für Windows x86-64 muss installiert und über den Python-Launcher `py` erreichbar
sein. `py -3.12 --version` muss `Python 3.12.6` ausgeben. Die Datei
`.python-version` allein installiert oder wechselt keinen Interpreter.

```powershell
py -3.12 --version
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip --version
.\.venv\Scripts\python.exe -m pip install -r requirements-dev.txt
.\.venv\Scripts\python.exe -m pip check
```

Für den reinen Betrieb statt `requirements-dev.txt` die Datei `requirements.txt`
installieren. Die direkte Angabe von `.venv\Scripts\python.exe` vermeidet eine
Verwechslung mit Anaconda oder einer anderen globalen Python-Installation;
eine Aktivierung der Umgebung ist nicht erforderlich.

Eine vorhandene funktionierende `.venv` für einen Wiederherstellungstest
beibehalten. Stattdessen z. B. eine Umgebung unter
`$env:TEMP\silvanus-backend-check` erstellen und deren `Scripts\python.exe`
für Installation und Tests verwenden. Eine virtuelle Umgebung wird neu
installiert und nicht von einem anderen Rechner kopiert.

## Backend starten

```powershell
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000 --workers 1
```

In einem zweiten Terminal prüfen:

```powershell
Invoke-RestMethod http://127.0.0.1:8000/health
```

Erwartet wird `status: ok`. Die API-Beschreibung ist unter
<http://127.0.0.1:8000/docs> erreichbar. Das Backend unterstützt für eine
Datenbank genau eine laufende Instanz. Beenden mit `Strg+C`; wartende Analysen
bleiben gespeichert und werden beim nächsten Start erneut eingereiht.

Standardmäßig liegt die Datenbank unter `data/silvanus.db`, die Audiodateien unter
`data/recordings/`, jeweils relativ zum **Repository-Hauptordner**. Die Verzeichnisse
werden bei Bedarf angelegt. Git sichert diese Daten nicht.

## Datenordner konfigurieren, sichern und umziehen

Neue Aufnahmen speichern in der Datenbank nur eine Dateikennung wie
`<aufnahme-id>.wav`. Analyse und Löschen beziehen sie immer auf den konfigurierten
Unterordner `recordings`; das aktuelle Terminalverzeichnis spielt dabei keine Rolle.

Für einen Datenordner außerhalb des Projekts vor dem Backendstart setzen:

```powershell
$env:SILVANUS_DATA_DIR = "D:\Silvanus-Daten"
```

Dieser Ordner enthält dann `silvanus.db` und `recordings/`. Der Wert muss ein
nicht leerer, absoluter Pfad sein. Ohne die Variable wird weiterhin der
`data`-Ordner im Projekt verwendet. Die Konfiguration wird beim Import der
Anwendung gelesen; nach Änderungen das Backend neu starten.

Für eine Sicherung oder einen Umzug:

1. Das Backend vollständig beenden, damit keine Analyse oder Löschung mehr läuft.
2. Den **gesamten Datenordner** einschließlich Datenbank, Audiodateien und eventuell
   vorhandener `.silvanus-delete-…`-Dateien sichern bzw. an den neuen Ort kopieren.
   Die Struktur `silvanus.db` neben `recordings/` beibehalten.
3. Bei einem externen Ziel `SILVANUS_DATA_DIR` auf den neuen Ordner setzen.
   Beim Umzug des gesamten Projekts kann `data/` unverändert mitkopiert werden.
4. Das Backend am neuen Ort starten und Aufnahmenliste sowie eine Analyse prüfen.

Beim ersten Start dieser Version werden bisherige absolute Standardpfade mit
dem Muster `…/recordings/<aufnahme-id>.wav` automatisch in relative Dateikennungen
umgewandelt. Das funktioniert auch nach dem Umzug und für gespeicherte Windows-,
UNC- oder POSIX-Pfade. Die Umstellung findet unter der Instanzsperre in einer
SQLite-Transaktion statt, bevor Löschungen wiederhergestellt und wartende
Analysen eingereiht werden. Sie verändert nur das Feld `file_path` und kann
beliebig oft ausgeführt werden. Dateien am alten Speicherort werden nicht angefasst.

**Vor diesem ersten Start den Datenordner sichern.** Die alte Backend-Version
kann die neuen relativen Kennungen nicht korrekt auflösen; für eine Rückkehr zur
alten Version deshalb auch die dazugehörige Datensicherung verwenden.

Unbekannte Pfadformate, abweichende Dateinamen und Verweise mit `..` werden nicht
automatisch umgeschrieben. Das Backend meldet die betroffenen Aufnahme-IDs im Log.
Solche Einträge müssen gesondert geprüft werden. Analyse und Löschen akzeptieren
keine fremden Speicherorte, anderen Aufnahme-Dateien oder symbolischen Links als
Audiodatei. Auch eine fehlende WAV-Datei wird durch die Pfadumstellung nicht ersetzt.

## Gemini optional konfigurieren

Aufnahmenverwaltung und lokale BirdNET-Analysen benötigen keinen Gemini-Schlüssel.
Für den Chat vor dem Backendstart in derselben PowerShell setzen:

```powershell
$geminiSecret = Read-Host "Gemini API-Schluessel" -AsSecureString
$env:GEMINI_API_KEY = [System.Net.NetworkCredential]::new('', $geminiSecret).Password
```

Optional lässt sich das Modell über `$env:GEMINI_MODEL` auswählen. Ohne diese
Variable gilt der Standard aus `app/services/agent/gemini_model.py`. Modellverfügbarkeit
und Zugang zum Anbieter sind unabhängig von der Paketinstallation.
Das Backend liest Prozess-Umgebungsvariablen; eine `.env`-Datei wird derzeit
**nicht automatisch geladen**. Zugangsdaten gehören nicht ins Repository.

## BirdNET und erste Analyse

Die Anwendung verwendet das akustische BirdNET-Modell **2.4** mit **LiteRT**.
`birdnet` und `ai-edge-litert` sind in der Laufzeitliste enthalten. TensorFlow
oder die optionalen BirdNET-Extras müssen für diesen Ausführungspfad nicht
zusätzlich installiert werden.

Das Modell wird erst beim ersten Analyseauftrag geladen. Noch nicht vorhandene
Modellgewichte werden durch BirdNET heruntergeladen; dafür ist Internetzugang
erforderlich. Ein erfolgreicher `/health`-Aufruf bestätigt noch keine Inferenz.
Für einen manuellen Modelltest eine eigene WAV-Datei unter
`data/samples/birds.wav` im Repository-Hauptordner ablegen und aus `backend`
ausführen:

```powershell
.\.venv\Scripts\python.exe -m scripts.check_birdnet_service
```

Dieser manuelle Test lädt das echte Modell und führt eine echte Analyse aus.
Er prüft den BirdNET-Adapter direkt; die Prozessisolation und das Zeitlimit der
Backend-Warteschlange werden dabei nicht verwendet.

## Zeitpunkt und Ort der Aufnahme

Im Datenbestand öffnet **Aufnahmedaten** den Zeitpunkt und den Standort oder
das Gebiet einer Aufnahme. Beide Felder lassen sich einzeln nachtragen,
korrigieren oder leeren, auch bei älteren Aufnahmen. Die Ortszeit enthält den
UTC-Versatz am Aufnahmeort, beispielsweise `2025-05-12 05:30+02:00`.

Beim Upload über `POST /recordings` sind die Formularfelder `recorded_at` und
`location` optional. Liste und Detailansicht der API liefern für unbekannte
Angaben `null`. Ein `PATCH /recordings/{id}` mit `{"location": "Südufer"}`
ändert nur den Standort. Ein explizites `null` leert das jeweilige Feld.

## Herkunft der Analyseergebnisse

Silvanus speichert bei jeder erfolgreichen Analyse die Modellkennung und
Modellversion, die Version des BirdNET-Pakets, Modellformat, Laufzeit und die
verwendeten Erkennungseinstellungen. Dazu gehören die Konfidenzschwelle, die
maximale Trefferzahl pro Segment, Segmentlänge und Überlappung. Diese Angaben,
der Erfolgszeitpunkt und die Treffer werden in derselben Transaktion gespeichert.
Das gilt auch für erfolgreiche Analysen mit null Treffern.

Im Ergebnisdialog stehen Modellversion und Konfidenzschwelle. Die vollständigen
Angaben liefert `GET /recordings/{id}/detections` unter `analysis_provenance`.
Der Zeitpunkt des zugehörigen Erfolgs steht in `last_successful_analysis_at`.
Ein Fehlversuch erhält die Angaben des vorherigen Erfolgs. Für Ergebnisse aus
älteren Datenbanken liefert die API `null` und der Dialog zeigt
„Analyseherkunft nicht erfasst“.

## Vergleiche im Analyse-Chat

Für eine Frage wie „Vergleiche die Aufnahmen vom Südufer im Mai und Juni“
kann der konfigurierte Gemini-Chat Aufnahmezeit, Standort und gespeicherte
Analyseherkunft über die Lesewerkzeuge abrufen. Bei einem Modell- oder
Einstellungswechsel gelten die neuen Bedingungen für künftige Analysen.
Jeder abgeschlossene Ergebnisstand behält seine Treffer und seine Herkunft.

Für mehrere zitierte Aufnahmen mit Ergebnissen prüft das Backend Modellkennung,
Modellversion, Paketversion, Modellformat, Laufzeit und die gespeicherten
Einstellungen. Unterschiede und fehlende Herkunft erscheinen direkt bei der
Chatantwort. Eine zitierte Bestandsseite zählt nur mit den dort gelesenen
Aufnahmen. Mehrere Erkennungen aus derselben Aufnahme zählen einmal.
Eine erfolgreiche Analyse mit null Treffern zählt ebenfalls mit.

## Analysezeitlimit und Herunterfahren

Das Backend führt BirdNET in einem separaten Prozess aus. Das geladene Modell
wird für weitere Aufträge wiederverwendet. Hängt die Inferenz oder stürzt der
Prozess ab, wird der Prozessbaum aufgeräumt; der nächste Auftrag bekommt einen
neuen Prozess. SQLite-Zugriffe und Ergebnistransaktionen bleiben im Backend.

Pro Aufnahme gilt standardmäßig ein Zeitlimit von **600 Sekunden**. Es umfasst
auch den ersten Modellabruf, das Laden und die Ergebnisaufbereitung. Für langsamere
Rechner oder Downloads vor dem Backendstart beispielsweise setzen:

```powershell
$env:SILVANUS_ANALYSIS_TIMEOUT_SECONDS = "1200"
```

Erlaubt sind positive, endliche Sekundenwerte. Ungültige Werte verhindern den
Backendstart. Ein Timeout oder Prozessfehler setzt den betroffenen Analyseversuch
auf `failed`; frühere erfolgreiche Ergebnisse bleiben erhalten. Danach wird der
nächste wartende Auftrag verarbeitet. Fehlerursachen stehen im Backend-Log.

Beim Herunterfahren werden keine weiteren wartenden Aufträge gestartet. Der
bereits übernommene Auftrag erhält **zwei Sekunden** zum Abschließen. Danach wird
die Inferenz einschließlich ihrer Kindprozesse abgebrochen und der laufende
Versuch als fehlgeschlagen abgeschlossen. Der Backend-Worker erhält anschließend
höchstens **zehn Sekunden** für seine Rückkehr und die Statusspeicherung. Ein
weiterhin blockierter Worker wird als Shutdown-Fehler gemeldet; die Instanzsperre
bleibt bis zu seinem tatsächlichen Ende und dem Aufräumen erhalten.

Wartende Aufträge behalten `queued` und ihre Analysekennung. Sie werden beim
nächsten Backendstart wieder aufgenommen. Abgebrochene laufende Analysen können
in der Oberfläche erneut gestartet werden. Unter Windows umfasst der Abbruch
über ein Job Object auch die intern von BirdNET gestarteten Prozesse.

## Analyse starten und Fehler wiederholen

Neue Uploads werden automatisch zur Analyse eingereiht. Eine noch nicht
analysierte Aufnahme (`uploaded`) kann mit „Analyse starten“ angefordert werden.
Bei `failed` bietet die Oberfläche „Analyse wiederholen“ an; bei `done` bleiben
Ergebnisse und Löschen verfügbar, aber kein weiterer Analysestart.

Die Regel gilt auch für direkte Aufrufe von `POST /recordings/{id}/analyze`:
`reanalyze: false` ist nur bei `uploaded` erlaubt, `reanalyze: true` nur bei
`failed`. Erfolgreiche Aufnahmen sowie wartende oder laufende Aufträge werden mit
HTTP 409 abgelehnt. Zusätzlich zur API-Prüfung erfolgt die Entscheidung atomar
in der Datenbank, damit ein veralteter Vorababruf keinen erfolgreichen Stand
erneut freigibt. Ablehnungen verändern weder Ergebnisse noch Analyse-Metadaten.

Fehlgeschlagene Datensätze aus älteren Versionen können noch Ergebnisse eines
früheren Erfolgs enthalten. Diese bleiben bis zum erfolgreichen Abschluss der
Wiederholung erhalten. Bereits gespeicherte wartende Aufträge werden beim
Backendstart weiterhin aufgenommen.

## Automatische Prüfung

Nach Installation von `requirements-dev.txt`, weiterhin aus `backend`:

```powershell
.\.venv\Scripts\python.exe -B -m unittest discover -s tests/setup -v
.\.venv\Scripts\python.exe -B -m pytest tests -q -rs -p no:cacheprovider
```

Die Setup-Tests prüfen Python-Version, festgelegte Paketversionen, vollständige
Abhängigkeiten, Anwendungsimporte und das Laden der Audio-Bibliotheken. Die
übrigen Tests verwenden temporäre Daten und simulierte Modellantworten; sie
benötigen weder Gemini-Schlüssel noch Modell-Downloads. Symlink-Tests können
unter Windows ohne entsprechende Berechtigung übersprungen werden. Details zur
Testsuite stehen in [tests/README.md](tests/README.md).
Die Prozess-Tests starten echte Python-Kindprozesse mit simulierter Inferenz,
prüfen Timeout/Abbruch einschließlich weiterer Kindprozesse und testen die
Wiederaufnahme wartender Aufträge aus SQLite.

## Abhängigkeiten aktualisieren

1. Änderungen in einer separaten Umgebung auf der Referenzplattform vornehmen.
2. Direkte Laufzeitabhängigkeiten berücksichtigen: `fastapi`, `pydantic`,
   `uvicorn`, `python-multipart`, `httpx`, `birdnet` und `ai-edge-litert`.
   Für die Tests kommt `pytest` hinzu.
3. Den aufgelösten Paketstand mit `python -m pip freeze` erfassen. In
   `requirements.txt` Laufzeit und indirekte Abhängigkeiten aktualisieren;
   ausschließlich zusätzliche Testpakete in `requirements-dev.txt` pflegen.
   Keine fremden Pakete einer globalen Entwicklungsumgebung übernehmen.
4. `pip check`, Setup-Tests und vollständige Testsuite ausführen. Bei Änderungen
   an BirdNET oder LiteRT zusätzlich den manuellen Modelltest durchführen.
5. Installation aus den aktualisierten Dateien in einer weiteren leeren Umgebung
   prüfen. Änderungen an Python erfordern auch eine aktualisierte
   `.python-version` und diese Anleitung.

`requirements-agent.txt` ist die frühere Ergänzung ausschließlich für den
Gemini-Adapter. Für vollständige Installationen ausschließlich die oben
beschriebenen Laufzeit- oder Entwicklungslisten verwenden.
