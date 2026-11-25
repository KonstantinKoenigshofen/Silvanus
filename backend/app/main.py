
import os
from pathlib import Path
from uuid import uuid4

from fastapi import FastAPI, File, Form, HTTPException, UploadFile, Request, Response, status
from pydantic import BaseModel
from contextlib import asynccontextmanager
from app.storage_paths import StoragePaths
from app.repositories.recording_path_migration import migrate_recording_paths

from app.api.chat import router as chat_router
from app.api.recording_context import Location, RecordedAt, RecordingContextPatch
from app.services.agent.agent_factory import create_agent_service

from app.services.recordings.audio_validator import (
    InvalidAudioError,
    validate_wav,
)
from app.services.recordings.file_storage import (
    FileTooLargeError,
    save_recording,
)

from app.repositories.recording_repository import (
    initialize_database,
    create_recording,
    get_recording as find_recording,
    list_recordings,
    update_recording_context,
    get_recording_analysis_metadata,
)

from app.repositories.detection_repository import (
    list_detections,
)

from app.repositories.analysis_repository import (
    get_recording_analysis_snapshot,
)

from app.repositories.analysis_job_repository import (
    request_recording_analysis,
    cancel_queued_analysis,
    recover_analysis_jobs,
)
from app.services.backend_lock import backend_instance_lock
from app.services.recordings.recording_deletion_service import (
    delete_recording,
    recover_recording_deletions,
    RecordingNotFoundError,
    RecordingDeletionConflict,
    RecordingDeletionError,
)

from app.services.birdnet.process_birdnet_service import ProcessBirdNETService
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.workers.analysis_worker import AnalysisWorker
from app.workers.analysis_queue import AnalysisQueue


# Beim Import dieses Moduls werden die Pfade einmal gesetzt. Von main.py aus führt
# parents[2] zum Projektordner, auch wenn der Server aus einem anderen Ordner startet.
PROJECT_ROOT = Path(__file__).resolve().parents[2]

STORAGE_PATHS = StoragePaths.from_environment(PROJECT_ROOT)
# Die WAV-Dateien liegen im Aufnahmeordner. DB_PATH ist der Pfad zur SQLite-Datei mit Metadaten und Treffern.
UPLOAD_DIR = STORAGE_PATHS.upload_dir
DB_PATH = STORAGE_PATHS.db_path

# Das Limit gilt pro WAV-Datei. save_recording zählt beim Schreiben die tatsächlich gelesenen Bytes.
MAX_UPLOAD_BYTES = 50 * 1024 * 1024


def create_analysis_queue() -> AnalysisQueue:
    """Isoliert die Inferenz; Status und Ergebnistransaktionen bleiben hier."""
    # Die Queue ruft den Worker auf. Der Worker sucht über den Analysedienst die
    # Audiodatei und lässt BirdNET in einem eigenen Prozess rechnen.
    birdnet_service = ProcessBirdNETService(
        timeout_seconds=float(os.environ.get("SILVANUS_ANALYSIS_TIMEOUT_SECONDS", "600")),
    )

    # Aufnahme-ID -> Audiodatei -> isolierte BirdNET-Inferenz
    analysis_service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=DB_PATH,
        upload_dir=UPLOAD_DIR,
    )

    # SQLite-Transaktionen werden niemals durch Prozessabbruch unterbrochen.
    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=DB_PATH,
    )

    return AnalysisQueue(
        worker=worker, cancel=birdnet_service.cancel, close=birdnet_service.close,
    )


@asynccontextmanager
async def lifespan(app: FastAPI):
    """Bereitet gespeicherte Aufträge vor und verwaltet den Worker."""
    analysis_queue = None
    with backend_instance_lock(
        DB_PATH,
        release_after=lambda: analysis_queue.shutdown_barrier if analysis_queue else None,
    ):
        # Vor der ersten HTTP-Anfrage bereitet FastAPI die Datenbank vor. Nur diese
        # Backend-Instanz darf unterbrochene Löschungen und Analyseaufträge bearbeiten.
        initialize_database(DB_PATH)
        migrate_recording_paths(DB_PATH, UPLOAD_DIR)
        recover_recording_deletions(DB_PATH, UPLOAD_DIR)
        queued_jobs = recover_analysis_jobs(DB_PATH)
        analysis_queue = create_analysis_queue()
        try:
            analysis_queue.start()
            # Über app.state erreichen alle Anfragen dieselbe Queue. Beim Neustart bekommt
            # sie die in SQLite wartenden Aufträge mit ihren ursprünglichen Kennungen zurück.
            app.state.analysis_queue = analysis_queue
            for job in queued_jobs:
                accepted = analysis_queue.submit(
                    job["recording_id"],
                    analysis_attempt_id=job["analysis_attempt_id"],
                )
                if not accepted:
                    raise RuntimeError("Gespeicherter Analyseauftrag konnte nicht eingereiht werden")
            # Hier ist der Start abgeschlossen. Während lifespan an yield pausiert, bedient
            # FastAPI die Routen. Beim Herunterfahren geht es im finally-Block weiter.
            yield
        finally:
            try:
                analysis_queue.stop()
            finally:
                app.state.analysis_queue = None



app = FastAPI(lifespan=lifespan, title="Silvanus API")



def create_chat_agent_service():
    """Verwendet die aktuelle Datenbank und liest Gemini-Konfiguration erst bei Bedarf."""
    return create_agent_service(DB_PATH)


# Ohne Klammern wird die Funktion hinterlegt. Erst eine Chat-Anfrage ruft sie auf.
# include_router macht den in api/chat.py definierten Endpunkt POST /chat erreichbar.
app.state.agent_service_factory = create_chat_agent_service
app.include_router(chat_router)


@app.get("/health")
def health():
    return {"status": "ok"}


def _enqueue_recording_analysis(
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
        DB_PATH,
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
        cancel_queued_analysis(DB_PATH, recording_id, analysis_attempt_id, previous_status)
        raise HTTPException(
            status_code=503, detail="Analysewarteschlange nicht verfügbar"
        ) from exc
    if not accepted:
        cancel_queued_analysis(DB_PATH, recording_id, analysis_attempt_id, previous_status)
        raise HTTPException(status_code=409, detail="Analyseauftrag bereits eingereiht")
    return analysis_attempt_id



# Der Dekorator verknüpft Methode und URL mit der Funktion darunter. Ein POST
# aus RecordingsApi.uploadRecording landet dadurch in upload_recording.
@app.post("/recordings", status_code=201)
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
            upload_dir=UPLOAD_DIR,
            max_bytes=MAX_UPLOAD_BYTES,
        )

    except FileTooLargeError as exc:
        raise HTTPException(
            status_code=413,
            detail=str(exc)
        ) from exc

    # 4. Metadaten in SQLite speichern
    try:
        create_recording(
            db_path=DB_PATH,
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
        analysis_attempt_id = _enqueue_recording_analysis(
            request,
            recording_id,
        )
    except HTTPException as exc:
        if exc.status_code not in (409, 503):
            raise

        response_data.update({
            "analysis_status": "not_queued",
            "analysis_attempt_id": None,
            "analysis_error": str(exc.detail),
        })
    else:
        response_data.update({
            "analysis_status": "queued",
            "analysis_attempt_id": analysis_attempt_id,
        })

    return response_data


@app.delete("/recordings/{recording_id}", status_code=status.HTTP_204_NO_CONTENT)
def remove_recording(recording_id: str) -> Response:
    try:
        delete_recording(DB_PATH, UPLOAD_DIR, recording_id)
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


@app.get("/recordings/{recording_id}")
def read_recording(recording_id: str):

    recording = find_recording(
        db_path=DB_PATH,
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


@app.patch("/recordings/{recording_id}", status_code=status.HTTP_204_NO_CONTENT)
def edit_recording_context(recording_id: str, context: RecordingContextPatch) -> Response:
    # Ein fehlendes Feld lässt den alten Wert stehen. Ein ausdrücklich gesendetes
    # null entfernt den gespeicherten Zeitpunkt oder Ort.
    changes = context.model_dump(exclude_unset=True)
    if context.recorded_at is not None:
        changes["recorded_at"] = context.recorded_at.isoformat()
    if not update_recording_context(DB_PATH, recording_id, changes):
        raise HTTPException(status_code=404, detail="Aufnahme nicht gefunden")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.get("/recordings")
def read_recordings():
    return list_recordings(db_path=DB_PATH)



class AnalyzeRecordingRequest(BaseModel):
    reanalyze: bool = False


@app.post(
    "/recordings/{recording_id}/analyze",
    status_code=status.HTTP_202_ACCEPTED,
)
def start_recording_analysis(
    recording_id: str,
    payload: AnalyzeRecordingRequest,
    request: Request,
):
    # 1. Prüfen, ob die Aufnahme existiert
    recording = find_recording(DB_PATH, recording_id)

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

    analysis_attempt_id = _enqueue_recording_analysis(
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


@app.get("/recordings/{recording_id}/detections")
def get_recording_detections(recording_id: str):
    """Liefert einen konsistenten Analyse-Snapshot."""

    # 1. Alle Analysedaten gemeinsam lesen
    snapshot = get_recording_analysis_snapshot(
        db_path=DB_PATH,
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

    # 3. API-Antwort zusammenstellen
    return {
        "recording_id": recording_id,
        "status": current_status,
        "last_successful_analysis_at": successful_at,
        "analysis_provenance": snapshot["analysis_provenance"],
        "results_state": results_state,
        "detections": snapshot["detections"],
    }
