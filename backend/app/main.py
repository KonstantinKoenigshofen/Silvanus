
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

app = FastAPI(title="Silvanus API")

PROJECT_ROOT = Path(__file__).resolve().parents[2]
UPLOAD_DIR = PROJECT_ROOT / "data" / "recordings"

# Maximale Uploadgröße: 50 MiB
MAX_UPLOAD_BYTES = 50 * 1024 * 1024


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/recordings", status_code=201)
def upload_recording(file: UploadFile = File(...)):

    # 1. Audiodatei validieren
    try:
        validate_wav(file.filename, file.file)

    except InvalidAudioError as exc:
        raise HTTPException(
            status_code=400,
            detail=str(exc)
        ) from exc

    # 2. Eindeutige ID erzeugen
    recording_id = str(uuid4())

    # 3. Datei mit Größenbegrenzung speichern
    try:
        save_recording(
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

    # 4. Erfolgreichen Upload bestätigen
    return {
        "id": recording_id,
        "status": "uploaded"
    }
