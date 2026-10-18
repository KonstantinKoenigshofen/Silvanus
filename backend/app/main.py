
from pathlib import Path
from uuid import uuid4

from fastapi import FastAPI, File, HTTPException, UploadFile

from app.services.audio_validator import (
    InvalidAudioError,
    validate_wav,
)
from app.services.file_storage import (
    FileTooLargeError,
    save_recording,
)

from app.repositories.recording_repository import (
    create_recording,
    get_recording as find_recording,
    list_recordings,
)


app = FastAPI(title="Silvanus API")

PROJECT_ROOT = Path(__file__).resolve().parents[2]

UPLOAD_DIR = PROJECT_ROOT / "data" / "recordings"
DB_PATH = PROJECT_ROOT / "data" / "ecosense.db"

MAX_UPLOAD_BYTES = 50 * 1024 * 1024


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/recordings", status_code=201)
def upload_recording(file: UploadFile = File(...)):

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
            file_path=file_path,
        )

    except Exception:
        # WAV-Datei entfernen, falls DB-Speicherung fehlschlägt
        file_path.unlink(missing_ok=True)
        raise

    return {
        "id": recording_id,
        "status": "uploaded"
    }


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
    }


@app.get("/recordings")
def read_recordings():
    return list_recordings(db_path=DB_PATH)
