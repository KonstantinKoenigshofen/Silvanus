
from pathlib import Path

from app.repositories.recording_repository import (
    claim_recording_for_analysis,
    claim_recording_for_reanalysis,
    finish_recording_analysis,
)
from app.repositories.analysis_repository import (
    complete_recording_analysis,
)


class AnalysisWorker:
    def __init__(self, analysis_service, db_path: Path):
        self.analysis_service = analysis_service
        self.db_path = db_path


    def process_recording(
        self,
        recording_id: str,
        *,
        reanalyze: bool = False,
        analysis_attempt_id: str | None = None,
    ) -> int:
        """Verarbeitet eine Aufnahme und speichert Ergebnisse."""

        # 1. Passende Übernahmefunktion auswählen
        if reanalyze:
            claimed = claim_recording_for_reanalysis(
                db_path=self.db_path,
                recording_id=recording_id,
            )
        else:
            claimed = claim_recording_for_analysis(
                db_path=self.db_path,
                recording_id=recording_id,
            )

        if not claimed:
            raise ValueError(
                f"Aufnahme kann nicht übernommen werden: "
                f"{recording_id}"
            )

        # 2. Aufnahme analysieren und Ergebnisse speichern
        try:
            detections = self.analysis_service.analyze_recording(
                recording_id
            )


            saved_count = complete_recording_analysis(
                db_path=self.db_path,
                recording_id=recording_id,
                detections=detections,
                analysis_attempt_id=analysis_attempt_id,
            )


            return saved_count

        # 3. Fehler behandeln
        except Exception:
            finish_recording_analysis(
                db_path=self.db_path,
                recording_id=recording_id,
                final_status="failed",
                analysis_attempt_id=analysis_attempt_id,
            )
            raise

