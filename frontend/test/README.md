# Flutter-Tests

Die Ordner richten sich nach dem hauptsächlich geprüften Baustein:

- `controllers/`: Zustandswechsel, Nebenläufigkeit und Ablaufsteuerung.
- `models/`: direkt geprüfte Datenmodelle und JSON-Verarbeitung.
- `services/`: HTTP-Clients, Zeitlimits und API-/Datenverträge.
- `screens/`: vollständige Ansichten, Navigation und Bedienabläufe.
- `widgets/`: einzelne sichtbare Bausteine wie Logo und Quellenanzeige.

Einige Controller- und HTTP-Tests verwenden `testWidgets` für kontrollierte Zeitsteuerung. Sie gehören deshalb weiterhin zum geprüften Controller beziehungsweise Service. Gemischte Vertragsdateien liegen zunächst bei `services/`, weil sie Modellvalidierung über die API-Grenze mitprüfen.

Alle Befehle im Frontend-Verzeichnis ausführen:

```powershell
flutter test
flutter analyze
flutter test test/controllers
flutter test test/widgets/app_brand_test.dart
```

Neue Tests dem passenden Ordner zuordnen und ihre Dateien mit `_test.dart` beenden. Die bisherigen Testdateien nutzen `package:frontend/...`-Imports, die unabhängig vom Testunterordner sind. Sie verwenden simulierte HTTP-Antworten; das kleine Logo-Testbild ist in der Testdatei eingebettet.

## Analyse-Polling und Folgeversuche

`screens/analysis_retry_policy_test.dart` prüft die Bedienregel: Erststart bei
`uploaded`, „Analyse wiederholen“ bei `failed`, kein Start bei `done`. Dazu gehören
Doppelklicks und ein gespeicherter Callback, der nach dem erfolgreichen Abschluss
erneut aufgerufen wird. Die Controller-Tests prüfen zusätzlich, dass ein bekannter
Erfolg auch bei direktem Aufruf mit beiden Werten von `reanalyze` keinen POST sendet.

`controllers/analysis_polling_controller_test.dart` und
`screens/persisted_analysis_polling_test.dart` prüfen auch Folgeanalysen aus
anderen Clients: Ein Versuch kann zwischen zwei Abfragen abgeschlossen und durch
einen weiteren ersetzt worden sein. Die Oberfläche folgt dann dem aktiven Auftrag
oder gibt bei einem bestätigten Endstatus die Bedienung frei und stoppt das Polling.
Dabei wird kein zusätzlicher Analyseauftrag gesendet.

Die Frische einer Antwort ergibt sich aus der Reihenfolge der Anfragen und der
Registrierung bestätigter Aufträge, nicht aus dem Vergleich von UUIDs. Ein vor der
Bestätigung gestarteter GET darf die neue Beobachtung nicht beenden; ebenso wenig
darf ein überholter GET einen neueren Listenabruf verdrängen. Tests für verspätete
Antworten halten deshalb einen bereits gestarteten Abruf mit einem `Completer`
offen und beantworten ihn erst nach der neuen Bestätigung.

Ein danach gestarteter, weiterhin aktueller GET liest den verbindlichen
Backendstand. `done`/`failed` mit Abschlusskennung und ohne aktive Kennung beendet
die Beobachtung auch dann, wenn die Abschlusskennung zu einem Folgeversuch gehört.
Ein aktiver Auftrag, widersprüchliche Kennungen oder eine fehlende Abschlusskennung
geben eine Beobachtung mit bekannter Versuchskennung nicht frei. Die bestehende
Kompatibilität für ältere Antworten ohne Versuchskennungen bleibt erhalten.
