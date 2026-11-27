# Prüft Schemapflege und Wiederherstellung beim Backendstart.

import sqlite3
from contextlib import closing
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.services.backend_lock import backend_instance_lock


def schema_version():
    with closing(sqlite3.connect(config.DB_PATH)) as connection:
        return connection.execute("PRAGMA user_version").fetchone()[0]


# Eine unbekannte Aufnahme muss sofort nach dem Start regulär mit 404 beantwortet
# werden können. Das setzt voraus, dass die nötigen Tabellen schon existieren.
def test_detections_returns_404_with_a_fresh_database():
    assert not config.DB_PATH.exists()

    for _ in range(2):
        with TestClient(main.app, raise_server_exceptions=False) as client:
            assert client.get("/recordings/missing/detections").status_code == 404
        assert schema_version() == 1


def test_startup_migrates_under_lock_before_recovering_recordings_and_jobs(monkeypatch):
    config.UPLOAD_DIR.mkdir()
    stage = config.UPLOAD_DIR / ".silvanus-delete-old.wav"
    stage.write_bytes(b"saved audio")
    with closing(sqlite3.connect(config.DB_PATH)) as connection, connection:
        connection.execute("""
            CREATE TABLE recordings (
                id TEXT PRIMARY KEY, filename TEXT, file_path TEXT, status TEXT,
                uploaded_at TEXT, current_analysis_attempt_id TEXT
            )
            """)
        connection.execute(
            "INSERT INTO recordings VALUES (?, ?, ?, ?, ?, ?)",
            ("old", "birds.wav", "/old/recordings/old.wav", "queued", "upload", "waiting"),
        )

    def accept(recording_id, *, analysis_attempt_id):
        assert (recording_id, analysis_attempt_id) == ("old", "waiting")
        assert schema_version() == 1
        assert (config.UPLOAD_DIR / "old.wav").read_bytes() == b"saved audio"
        assert not stage.exists()
        with closing(sqlite3.connect(config.DB_PATH)) as connection:
            assert connection.execute("SELECT file_path FROM recordings").fetchone() == ("old.wav",)
        return True

    queue = Mock()
    queue.submit.side_effect = accept
    monkeypatch.setattr(main, "create_analysis_queue", lambda: queue)

    with backend_instance_lock(config.DB_PATH):
        with pytest.raises(RuntimeError, match="bereits eine Backend-Instanz"):
            with TestClient(main.app):
                pytest.fail("Die Instanzsperre muss den Start verhindern")
        assert schema_version() == 0
        assert stage.exists()

    with TestClient(main.app):
        queue.submit.assert_called_once_with("old", analysis_attempt_id="waiting")


def test_startup_rejects_newer_schema_before_recovery(monkeypatch):
    with closing(sqlite3.connect(config.DB_PATH)) as connection:
        connection.execute("PRAGMA user_version = 42")
    before = config.DB_PATH.read_bytes()
    recovery = Mock(side_effect=AssertionError("Die Wiederherstellung darf noch nicht laufen"))
    monkeypatch.setattr(main, "migrate_recording_paths", recovery)

    with pytest.raises(RuntimeError, match="SQLite-Schemaversion 42 wird nicht unterstützt"):
        with TestClient(main.app):
            pytest.fail("Der Start muss bei einer unbekannten Schemaversion fehlschlagen")

    recovery.assert_not_called()
    assert config.DB_PATH.read_bytes() == before
