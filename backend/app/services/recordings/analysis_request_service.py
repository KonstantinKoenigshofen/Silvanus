"""Fordert eine Aufnahme für die Analyse an und benachrichtigt die Queue."""

from pathlib import Path
from typing import Protocol
from uuid import uuid4

from app.repositories.analysis_job_repository import (
    cancel_queued_analysis,
    request_recording_analysis,
)
from app.repositories.recording_repository import get_recording


class AnalysisJobQueue(Protocol):
    def submit(self, recording_id: str, *, analysis_attempt_id: str) -> bool: ...


class AnalysisRecordingNotFound(LookupError):
    pass


class AnalysisRequestConflict(ValueError):
    def __init__(
        self,
        message: str = "Analyse im aktuellen Status nicht erlaubt",
        *,
        recording_status: str | None = None,
    ):
        super().__init__(message)
        self.recording_status = recording_status


class AnalysisQueueUnavailable(RuntimeError):
    pass


def request_analysis(
    db_path: Path,
    analysis_queue: AnalysisJobQueue | None,
    recording_id: str,
    *,
    reanalyze: bool = False,
) -> str:
    """Speichert den Auftrag vor der Übergabe und gibt seine Versuchs-ID zurück."""
    recording = get_recording(db_path, recording_id)
    if recording is None:
        raise AnalysisRecordingNotFound("Aufnahme nicht gefunden")

    # Der gelesene Status dient der Fehlermeldung. Das Repository entscheidet
    # beim Einreihen unter der SQLite-Schreibsperre über die Zulässigkeit.
    current_status = recording["status"]
    expected_status = "failed" if reanalyze else "uploaded"
    conflicting_status = current_status if current_status != expected_status else None

    if analysis_queue is None:
        if conflicting_status is not None:
            raise AnalysisRequestConflict(recording_status=conflicting_status)
        raise AnalysisQueueUnavailable("Analysewarteschlange nicht verfügbar")

    analysis_attempt_id = str(uuid4())
    previous_status = request_recording_analysis(
        db_path, recording_id, analysis_attempt_id, reanalyze=reanalyze,
    )
    if previous_status is None:
        raise AnalysisRequestConflict(recording_status=conflicting_status)

    try:
        accepted = analysis_queue.submit(recording_id, analysis_attempt_id=analysis_attempt_id)
    except RuntimeError as exc:
        cancel_queued_analysis(db_path, recording_id, analysis_attempt_id, previous_status)
        raise AnalysisQueueUnavailable("Analysewarteschlange nicht verfügbar") from exc

    if not accepted:
        cancel_queued_analysis(db_path, recording_id, analysis_attempt_id, previous_status)
        raise AnalysisRequestConflict("Analyseauftrag bereits eingereiht")

    return analysis_attempt_id
