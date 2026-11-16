
from pathlib import Path
from app.storage_paths import resolve_recording_path

from app.repositories.recording_repository import (
    get_recording,
)


class RecordingAnalysisService:
    def __init__(self, birdnet_service, db_path: Path, upload_dir: Path):
        self.birdnet_service = birdnet_service
        self.db_path = db_path
        self.upload_dir = upload_dir

    def analyze_recording(
        self,
        recording_id: str,
    ) -> list[dict]:
        """Analysiert eine Aufnahme und gibt Erkennungen zurück."""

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

        # 3. BirdNET-Analyse ausführen
        detections = self.birdnet_service.analyze(
            audio_path
        )

        # 4. Erkennungen zurückgeben, NICHT speichern
        return detections
