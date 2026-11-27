"""Moving a complete data directory must preserve analysis and deletion."""
from contextlib import closing
import io
from pathlib import Path
import shutil
import sqlite3
from unittest.mock import Mock
import wave

from fastapi.testclient import TestClient
import pytest

from app import config, main
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.services.recordings.recording_deletion_service import delete_recording


# Erzeugt Audiodaten für einen WAV-Upload, der sich nach einem Ordnerumzug wiederfinden lassen
# soll.
def wav_bytes():
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(16000)
        audio.writeframes(b"\0\0" * 160)
    return buffer.getvalue()


# Für den Umzug ist entscheidend, was SQLite speichert. Erst beim Zugriff wird
# der Dateiname mit dem aktuell eingestellten Aufnahmeordner verbunden.
def test_new_upload_stores_only_the_managed_filename(monkeypatch):
    queue = Mock()
    queue.submit.return_value = True
    monkeypatch.setattr(main, "create_analysis_queue", lambda: queue)
    with TestClient(main.app) as client:
        response = client.post("/recordings", files={"file": ("forest.wav", wav_bytes(), "audio/wav")})
    assert response.status_code == 201
    identifier = response.json()["id"]
    row = get_recording(config.DB_PATH, identifier)
    assert row["file_path"] == f"{identifier}.wav"
    assert (config.UPLOAD_DIR / row["file_path"]).read_bytes() == wav_bytes()


# Prüft, dass der kopierte Bestand seine eigene WAV verwendet und die alte Kopie unberührt
# bleibt.
@pytest.mark.parametrize("legacy_path", [False, True])
def test_copied_data_uses_new_audio_and_leaves_old_copy_untouched(tmp_path, monkeypatch, legacy_path):
    old = tmp_path / "old" / "data"
    audio = old / "recordings" / "r1.wav"
    audio.parent.mkdir(parents=True)
    audio.write_bytes(wav_bytes())
    db = old / "silvanus.db"
    migrate_database(db)
    create_recording(db, "r1", "forest.wav", audio if legacy_path else Path("r1.wav"))
    with closing(sqlite3.connect(db)) as connection:
        connection.execute("UPDATE recordings SET status='queued', current_analysis_attempt_id='attempt-1', analysis_queued_at='2026-01-01'")
        connection.commit()
    old_db = db.read_bytes()
    relocated = tmp_path / "new" / "data"
    shutil.copytree(old, relocated)
    monkeypatch.setattr(config, "DB_PATH", relocated / "silvanus.db")
    monkeypatch.setattr(config, "UPLOAD_DIR", relocated / "recordings")
    queue = Mock()
    queue.submit.return_value = True
    monkeypatch.setattr(main, "create_analysis_queue", lambda: queue)

    with TestClient(main.app):
        queue.submit.assert_called_once_with("r1", analysis_attempt_id="attempt-1")
        row = get_recording(config.DB_PATH, "r1")
        assert row["file_path"] == "r1.wav"
        inference = Mock(return_value=[])
        service = RecordingAnalysisService(Mock(analyze=inference), config.DB_PATH, config.UPLOAD_DIR)
        service.analyze_recording("r1")
        inference.assert_called_once_with(relocated / "recordings" / "r1.wav")

    with closing(sqlite3.connect(config.DB_PATH)) as connection:
        connection.execute("UPDATE recordings SET status='done', current_analysis_attempt_id=NULL")
        connection.commit()
    delete_recording(config.DB_PATH, config.UPLOAD_DIR, "r1")
    assert get_recording(config.DB_PATH, "r1") is None
    assert not (relocated / "recordings" / "r1.wav").exists()
    assert audio.read_bytes() == wav_bytes()
    assert db.read_bytes() == old_db


# Prüft das Wiederherstellen einer unterbrochenen Löschung im umgezogenen Datenordner.
def test_startup_recovers_staged_deletion_after_directory_move(tmp_path, monkeypatch):
    old = tmp_path / "old" / "data"
    audio = old / "recordings" / "r1.wav"
    audio.parent.mkdir(parents=True)
    stage = audio.with_name(".silvanus-delete-r1.wav")
    stage.write_bytes(wav_bytes())
    migrate_database(old / "silvanus.db")
    create_recording(old / "silvanus.db", "r1", "forest.wav", audio)
    relocated = tmp_path / "new" / "data"
    shutil.copytree(old, relocated)
    monkeypatch.setattr(config, "DB_PATH", relocated / "silvanus.db")
    monkeypatch.setattr(config, "UPLOAD_DIR", relocated / "recordings")
    monkeypatch.setattr(main, "create_analysis_queue", lambda: Mock())
    with TestClient(main.app):
        assert (config.UPLOAD_DIR / "r1.wav").read_bytes() == wav_bytes()
        assert not (config.UPLOAD_DIR / stage.name).exists()
        assert get_recording(config.DB_PATH, "r1")["file_path"] == "r1.wav"
    assert stage.read_bytes() == wav_bytes()
