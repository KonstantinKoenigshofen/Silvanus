# Silvanus-Branding

| Datei | Verwendung |
| --- | --- |
| `silvanus_logo.png` | Bildmarke mit Schriftzug oben links in der App-Bar |
| `silvanus_icon.png` | Bildmarke ohne Schriftzug im Kopf der Chat-Antwortkarten |

Beide Dateien sind eigene PNGs. Transparenter Hintergrund und wenig leerer Rand eignen sich gut. Die App erhält Farben und Seitenverhältnis. Das Logo soll auf der dunklen App-Bar gut lesbar sein, das Chat-Icon auf dem hellen Kartenhintergrund.

Für das Icon eignet sich eine quadratische Datei mit 256 oder 512 Pixeln Kantenlänge. Flutter skaliert sie auf die Anzeigefläche im Kartenkopf.

Fehlt eine Datei oder ist sie nicht lesbar, verwendet die App die bisherige Marke beziehungsweise das Blatt-Icon als Ersatz. Nach dem ersten Hinzufügen oder Austauschen einer Bilddatei Flutter vollständig neu starten.
