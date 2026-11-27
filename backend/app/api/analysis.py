# Stellt die HTTP-Endpunkte für Analyseaufträge und gespeicherte Erkennungen bereit.

from typing import Literal

from fastapi import APIRouter, HTTPException, Request, status
from pydantic import BaseModel

from app import config
from app.analysis_result import AudioDetection, is_blank_species_name
from app.repositories.analysis_repository import get_recording_analysis_snapshot
from app.services.recordings.analysis_request_service import (
    AnalysisQueueUnavailable,
    AnalysisRecordingNotFound,
    AnalysisRequestConflict,
    request_analysis,
)


router = APIRouter(prefix="/recordings", tags=["Analysen"])


# Validiert die Option für einen erneuten Analyseversuch in der Startanfrage.
class AnalyzeRecordingRequest(BaseModel):
    reanalyze: bool = False


# Übersetzt den angeforderten Erst- oder Wiederholungsversuch in eine HTTP-Antwort.
@router.post(
    "/{recording_id}/analyze",
    status_code=status.HTTP_202_ACCEPTED,
)
def start_recording_analysis(
    recording_id: str,
    payload: AnalyzeRecordingRequest,
    request: Request,
):
    try:
        analysis_attempt_id = request_analysis(
            config.DB_PATH,
            getattr(request.app.state, "analysis_queue", None),
            recording_id,
            reanalyze=payload.reanalyze,
        )
    except AnalysisRecordingNotFound as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except AnalysisRequestConflict as exc:
        detail = str(exc)
        if exc.recording_status is not None:
            detail = f"Analyse im Status '{exc.recording_status}' nicht erlaubt"
        raise HTTPException(status_code=409, detail=detail) from exc
    except AnalysisQueueUnavailable as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc

    # HTTP 202 bestätigt die Annahme. Den Fortschritt liest das Frontend in späteren Anfragen.
    return {
        "recording_id": recording_id,
        "status": "queued",
        "analysis_attempt_id": analysis_attempt_id,
    }


class AnalysisResultsResponse(BaseModel):
    recording_id: str
    status: str
    last_successful_analysis_at: str | None
    analysis_provenance: dict | None
    results_state: Literal["none", "current", "previous"]
    detections: list[AudioDetection]


@router.get("/{recording_id}/detections", response_model=AnalysisResultsResponse)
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

    detections = snapshot["detections"]
    if any(is_blank_species_name(detection["species_name"]) for detection in detections):
        raise HTTPException(
            status_code=409,
            detail={
                "code": "invalid_stored_detection",
                "recording_id": recording_id,
                "message": (
                    "In den gespeicherten Analyseergebnissen fehlt bei "
                    "mindestens einem Treffer der Artname."
                ),
            },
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
        "detections": detections,
    }
