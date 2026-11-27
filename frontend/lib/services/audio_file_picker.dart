// Definiert die Schnittstelle zur WAV-Dateiauswahl, die der Controller von der
// App erhält.

/// Ergebnis der Dateiauswahl; die native Implementierung bleibt in main.dart.
typedef AudioFileSelection = ({String filename, List<int> bytes});

// Der Controller erhält die Auswahl als Funktion. null bedeutet, dass der
// Dateidialog ohne Auswahl geschlossen wurde.
typedef PickAudioFile = Future<AudioFileSelection?> Function();
