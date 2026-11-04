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
