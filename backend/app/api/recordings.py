# Stellt Upload, Abruf, Bearbeitung und Löschung von Aufnahmen über HTTP bereit.

from pathlib import Path
from uuid import uuid4

from fastapi import APIRouter, File, Form, HTTPException, Request, Response, UploadFile, status

from app import config
from app.api.recording_context import Location, RecordedAt, RecordingContextPatch
from app.repositories.recording_repository import (
    create_recording,
    get_recording as find_recording,
    list_recordings,
    update_recording_context,
)
from app.services.recordings.analysis_request_service import (
    AnalysisQueueUnavailable,
    AnalysisRecordingNotFound,
    AnalysisRequestConflict,
    request_analysis,
)
from app.services.recordings.audio_validator import InvalidAudioError, validate_wav
from app.services.recordings.file_storage import FileTooLargeError, save_recording
from app.services.recordings.recording_deletion_service import (
    RecordingDeletionConflict,
    RecordingDeletionError,
    RecordingNotFoundError,
    delete_recording,
)


# Der gemeinsame Präfix gilt für jede Route in dieser Datei.
router = APIRouter(prefix="/recordings", tags=["Aufnahmen"])


# Der Dekorator verknüpft Methode und URL mit der Funktion darunter. Ein POST
# aus RecordingsApi.uploadRecording landet dadurch in upload_recording.
# Prüft und speichert die hochgeladene WAV-Datei und stößt ihre erste Analyse an.
@router.post("", status_code=201)
def upload_recording(
    request: Request,
    file: UploadFile = File(...),
    recorded_at: RecordedAt | None = Form(None),
    location: Location | None = Form(None),
):

    # 1. Datei validieren
    try:
        validate_wav(file.filename, file.file)

    except InvalidAudioError as exc:
        raise HTTPException(
            status_code=400,
            detail=str(exc)
        ) from exc

    # 2. Eindeutige ID erstellen
    recording_id = str(uuid4())

    # 3. Audiodatei speichern
    try:
        file_path = save_recording(
            audio_stream=file.file,
            recording_id=recording_id,
            upload_dir=config.UPLOAD_DIR,
            max_bytes=config.MAX_UPLOAD_BYTES,
        )

    except FileTooLargeError as exc:
        raise HTTPException(
            status_code=413,
            detail=str(exc)
        ) from exc

    # 4. Metadaten in SQLite speichern
    try:
        create_recording(
            db_path=config.DB_PATH,
            recording_id=recording_id,
            filename=file.filename,
            file_path=Path(file_path.name),
            recorded_at=recorded_at.isoformat() if recorded_at is not None else None,
            location=location,
        )

    except Exception:
        # WAV-Datei entfernen, falls DB-Speicherung fehlschlägt
        file_path.unlink(missing_ok=True)
        raise

    # WAV und Datenbankeintrag sind gespeichert. Die Antwort teilt dem Frontend
    # zusätzlich mit, ob die automatische Analyse eingereiht werden konnte.
    response_data = {
        "id": recording_id,
        "status": "uploaded",
    }

    try:
        analysis_attempt_id = request_analysis(
            config.DB_PATH,
            getattr(request.app.state, "analysis_queue", None),
            recording_id,
        )
    except (AnalysisQueueUnavailable, AnalysisRecordingNotFound, AnalysisRequestConflict) as exc:
        response_data.update({
            "analysis_status": "not_queued",
            "analysis_attempt_id": None,
            "analysis_error": str(exc),
        })
    else:
        response_data.update({
            "analysis_status": "queued",
            "analysis_attempt_id": analysis_attempt_id,
        })

    return response_data


# Löscht die Aufnahme samt Treffern und gibt bei Erfolg HTTP 204 zurück.
@router.delete("/{recording_id}", status_code=status.HTTP_204_NO_CONTENT)
def remove_recording(recording_id: str) -> Response:
    try:
        delete_recording(config.DB_PATH, config.UPLOAD_DIR, recording_id)
    except RecordingNotFoundError as exc:
        raise HTTPException(status_code=404, detail="Aufnahme nicht gefunden") from exc
    except RecordingDeletionConflict as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except RecordingDeletionError as exc:
        raise HTTPException(
            status_code=503,
            detail="Aufnahme konnte nicht gelöscht werden. Bitte später erneut versuchen.",
        ) from exc
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# Liefert die Metadaten und den aktuellen Analysestatus einer einzelnen Aufnahme.
@router.get("/{recording_id}")
def read_recording(recording_id: str):

    recording = find_recording(
        db_path=config.DB_PATH,
        recording_id=recording_id,
    )

    if recording is None:
        raise HTTPException(
            status_code=404,
            detail="Aufnahme nicht gefunden"
        )

    return {
        "id": recording["id"],
        "filename": recording["filename"],
        "status": recording["status"],
        "uploaded_at": recording["uploaded_at"],
        "recorded_at": recording["recorded_at"],
        "location": recording["location"],
        "current_analysis_attempt_id": recording["current_analysis_attempt_id"],
    }


# Übernimmt die ausdrücklich gesendeten Änderungen an Aufnahmezeit und Ort.
@router.patch("/{recording_id}", status_code=status.HTTP_204_NO_CONTENT)
def edit_recording_context(recording_id: str, context: RecordingContextPatch) -> Response:
    # Ein fehlendes Feld lässt den alten Wert stehen. Ein ausdrücklich gesendetes
    # null entfernt den gespeicherten Zeitpunkt oder Ort.
    changes = context.model_dump(exclude_unset=True)
    if context.recorded_at is not None:
        changes["recorded_at"] = context.recorded_at.isoformat()
    if not update_recording_context(config.DB_PATH, recording_id, changes):
        raise HTTPException(status_code=404, detail="Aufnahme nicht gefunden")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# Liefert die Aufnahmenliste, aus der Flutter den Datenbestand aufbaut.
@router.get("")
def read_recordings():
    return list_recordings(db_path=config.DB_PATH)
