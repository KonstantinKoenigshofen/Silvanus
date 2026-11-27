# Ermittelt zu einer gespeicherten Aufnahme die WAV-Datei und übergibt sie an BirdNET.


from pathlib import Path
from app.analysis_result import AnalysisResult
from app.storage_paths import resolve_recording_path

from app.repositories.recording_repository import (
    get_recording,
)


# Löst eine Aufnahme-ID zur gespeicherten WAV-Datei auf und liefert deren
# BirdNET-Ergebnis.
class RecordingAnalysisService:
    # Verbindet die Suche nach der gespeicherten WAV mit dem Dienst für ihre Analyse.
    def __init__(self, birdnet_service, db_path: Path, upload_dir: Path):
        self.birdnet_service = birdnet_service
        self.db_path = db_path
        self.upload_dir = upload_dir

    def analyze_recording(
        self,
        recording_id: str,
    ) -> AnalysisResult:
        """Liefert die Erkennungen und ihre Analyseherkunft."""

        # 1. Aufnahme aus der Datenbank laden
        recording = get_recording(
            self.db_path,
            recording_id,
        )

        if recording is None:
            raise ValueError(
                f"Aufnahme nicht gefunden: {recording_id}"
            )

        # 2. Dateipfad ermitteln
        audio_path = resolve_recording_path(self.upload_dir, recording_id, recording["file_path"])

        # Ab hier braucht BirdNET nur noch den Dateipfad. Das zurückgegebene Ergebnis
        # geht an den Worker, der Treffer und Analysezustand gemeinsam speichert.
        return self.birdnet_service.analyze(audio_path)
