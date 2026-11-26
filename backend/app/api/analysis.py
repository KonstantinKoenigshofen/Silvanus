from uuid import uuid4

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel

from app import config
from app.repositories.analysis_job_repository import cancel_queued_analysis, request_recording_analysis
from app.repositories.analysis_repository import get_recording_analysis_snapshot
from app.repositories.recording_repository import get_recording as find_recording


router = APIRouter(prefix="/recordings", tags=["Analysen"])


# Upload und manueller Analysestart benutzen denselben Weg von SQLite zur Queue.
def enqueue_recording_analysis(
    request: Request,
    recording_id: str,
    *,
    reanalyze: bool = False,
) -> str:
    """Speichert einen Auftrag und benachrichtigt danach die RAM-Queue."""
    analysis_queue = getattr(request.app.state, "analysis_queue", None)
    if analysis_queue is None:
        raise HTTPException(status_code=503, detail="Analysewarteschlange nicht verfügbar")

    # Eine Aufnahme behält ihre ID. Jeder Analyseversuch bekommt eine eigene, damit
    # ein verspätetes Ergebnis eindeutig seinem Auftrag zugeordnet werden kann.
    analysis_attempt_id = str(uuid4())
    previous_status = request_recording_analysis(
        config.DB_PATH,
        recording_id,
        analysis_attempt_id,
        reanalyze=reanalyze,
    )
    if previous_status is None:
        raise HTTPException(status_code=409, detail="Analyse im aktuellen Status nicht erlaubt")

    # Der Auftrag steht bereits in SQLite. Scheitert die Übergabe an den Worker,
    # stellt cancel_queued_analysis den vorherigen Status dieses Versuchs wieder her.
    try:
        accepted = analysis_queue.submit(
            recording_id,
            analysis_attempt_id=analysis_attempt_id,
        )
    except RuntimeError as exc:
        cancel_queued_analysis(config.DB_PATH, recording_id, analysis_attempt_id, previous_status)
        raise HTTPException(
            status_code=503, detail="Analysewarteschlange nicht verfügbar"
        ) from exc
    if not accepted:
        cancel_queued_analysis(config.DB_PATH, recording_id, analysis_attempt_id, previous_status)
        raise HTTPException(status_code=409, detail="Analyseauftrag bereits eingereiht")
    return analysis_attempt_id


class AnalyzeRecordingRequest(BaseModel):
    reanalyze: bool = False


@router.post(
    "/{recording_id}/analyze",
    status_code=status.HTTP_202_ACCEPTED,
)
def start_recording_analysis(
    recording_id: str,
    payload: AnalyzeRecordingRequest,
    request: Request,
):
    # 1. Prüfen, ob die Aufnahme existiert
    recording = find_recording(config.DB_PATH, recording_id)

    if recording is None:
        raise HTTPException(
            status_code=404,
            detail="Aufnahme nicht gefunden",
        )

    # 2. Prüfen, ob die Analyse erlaubt ist
    current_status = recording["status"]

    if payload.reanalyze:
        allowed = current_status == "failed"
    else:
        allowed = current_status == "uploaded"

    if not allowed:
        raise HTTPException(
            status_code=409,
            detail=(
                f"Analyse im Status '{current_status}' "
                "nicht erlaubt"
            ),
        )

    analysis_attempt_id = enqueue_recording_analysis(
        request,
        recording_id,
        reanalyze=payload.reanalyze,
    )

    # HTTP 202 bestätigt die Annahme. Den Fortschritt liest das Frontend in späteren Anfragen.
    return {
        "recording_id": recording_id,
        "status": "queued",
        "analysis_attempt_id": analysis_attempt_id,
    }


@router.get("/{recording_id}/detections")
def get_recording_detections(recording_id: str):
    """Liefert einen konsistenten Analyse-Snapshot."""

    # 1. Alle Analysedaten gemeinsam lesen
    snapshot = get_recording_analysis_snapshot(
        db_path=config.DB_PATH,
        recording_id=recording_id,
    )

    if snapshot is None:
        raise HTTPException(
            status_code=404,
            detail="Aufnahme nicht gefunden",
        )

    # Ein früherer Erfolg kann auch null Treffer enthalten. Der Zeitpunkt zeigt,
    # ob überhaupt Ergebnisse vorliegen. Der Status bestimmt, wie aktuell sie sind.
    current_status = snapshot["status"]
    successful_at = snapshot[
        "last_successful_analysis_at"
    ]

    if successful_at is None:
        results_state = "none"
    elif current_status == "done":
        results_state = "current"
    else:
        results_state = "previous"

    return {
        "recording_id": recording_id,
        "status": current_status,
        "last_successful_analysis_at": successful_at,
        "analysis_provenance": snapshot["analysis_provenance"],
        "results_state": results_state,
        "detections": snapshot["detections"],
    }
