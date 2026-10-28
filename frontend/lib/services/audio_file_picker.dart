/// Ergebnis der Dateiauswahl; die native Implementierung bleibt in main.dart.
typedef AudioFileSelection = ({String filename, List<int> bytes});

typedef PickAudioFile = Future<AudioFileSelection?> Function();
