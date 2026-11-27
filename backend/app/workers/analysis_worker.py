# Verbindet die BirdNET-Analyse mit der Fortschritts- und Ergebnisablage in SQLite.

from pathlib import Path

from app.repositories.analysis_job_repository import (
    claim_queued_analysis,
    fail_recording_analysis,
)
from app.repositories.analysis_repository import complete_recording_analysis


# Übernimmt einen gespeicherten Versuch, führt die Analyse aus und verbucht ihren
# Abschluss in SQLite.
class AnalysisWorker:
    # Verbindet die Audioanalyse mit der Datenbank, in der ihr Fortschritt festgehalten wird.
    def __init__(self, analysis_service, db_path: Path):
        self.analysis_service = analysis_service
        self.db_path = db_path

    def process_recording(
        self,
        recording_id: str,
        *,
        analysis_attempt_id: str,
    ) -> int:
        """Verarbeitet nur den dauerhaft angeforderten Analyseversuch."""
        # Die Queue übergibt beide IDs. Stimmen sie und wartet der Auftrag noch,
        # wechselt sein Datenbankstatus von queued auf processing.
        claimed = claim_queued_analysis(
            db_path=self.db_path,
            recording_id=recording_id,
            analysis_attempt_id=analysis_attempt_id,
        )
        if not claimed:
            raise ValueError(
                f"Aufnahme kann nicht übernommen werden: {recording_id}"
            )

        try:
            result = self.analysis_service.analyze_recording(recording_id)
            # Erst nach der Berechnung öffnet das Repository die Schreibtransaktion für die Ergebnisse.
            return complete_recording_analysis(
                db_path=self.db_path,
                recording_id=recording_id,
                detections=result["detections"],
                provenance=result["provenance"],
                analysis_attempt_id=analysis_attempt_id,
            )
        except Exception:
            # Eine veraltete Verarbeitung darf keinen neueren Versuch verändern.
            fail_recording_analysis(
                db_path=self.db_path,
                recording_id=recording_id,
                analysis_attempt_id=analysis_attempt_id,
            )
            raise

