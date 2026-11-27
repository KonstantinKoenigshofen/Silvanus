# Prüft die Verarbeitung gespeicherter Aufträge nach einem Neustart anhand ihrer
# bisherigen IDs.

import io
import wave
from pathlib import Path
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, main
from tests.analysis_examples import analysis_result

from app.repositories.analysis_job_repository import request_recording_analysis
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.detection_repository import list_detections


# Ersetzt die Modellberechnung durch einen beobachtbaren Analyselauf mit bekannten Treffern.
@pytest.fixture
def inference(monkeypatch):
    paths = []
    detections = [{"species_name": "Test Bird", "start_seconds": 0.0,
                   "end_seconds": 0.1, "confidence": 0.9}]

    # Zeichnet die analysierte WAV auf und gibt die für den Test festgelegten Treffer zurück.
    def analyze(self, path):
        paths.append(path)
        return analysis_result(detections)

    monkeypatch.setattr(main.ProcessBirdNETService, "analyze", analyze)
    loader = Mock(side_effect=AssertionError("Real model must not load"))
    monkeypatch.setattr(main.ProcessBirdNETService, "_start", loader)
    return paths, detections, loader


# Speichert eine WAV mit Metadaten und einem wartenden Auftrag für den Neustart.
def save_queued_recording(recording_id, attempt_id):
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(16000)
        audio.writeframes(b"\x00\x00" * 160)
    config.UPLOAD_DIR.mkdir(parents=True, exist_ok=True)
    path = config.UPLOAD_DIR / (recording_id + ".wav")
    path.write_bytes(buffer.getvalue())
    create_recording(config.DB_PATH, recording_id, path.name, path)
    assert request_recording_analysis(config.DB_PATH, recording_id, attempt_id) == "uploaded"
    return path


# Beim Neustart wird die Queue aus SQLite wieder aufgebaut. An der unveränderten
# Versuchs-ID erkennt der Test, dass derselbe wartende Auftrag fortgesetzt wird.
def test_restart_replays_saved_job_without_new_upload_or_new_attempt(
    prepared_database, inference, wait_for_analysis,
):
    paths, expected, loader = inference
    path = save_queued_recording("survivor", "persisted-attempt")
    # No RAM queue was notified: simulate a crash immediately after DB commit.
    with TestClient(main.app):
        wait_for_analysis("survivor")
    row = get_recording(config.DB_PATH, "survivor")
    assert row["status"] == "done"
    assert row["last_completed_analysis_attempt_id"] == "persisted-attempt"
    assert row["current_analysis_attempt_id"] is None
    assert row["analysis_queued_at"] is None
    assert paths == [path]
    assert list_detections(config.DB_PATH, "survivor") == expected
    # Another restart must not process a completed job again.
    with TestClient(main.app):
        pass
    assert paths == [path]
    loader.assert_not_called()


# Prüft, dass nach einem Teilfehler beim Neustart die noch offenen Aufträge wieder anlaufen
# können.
def test_partial_replay_preserves_unfinished_jobs_for_next_start(
    prepared_database, inference, monkeypatch, wait_for_analysis,
):
    paths, _, loader = inference
    first_path = save_queued_recording("first", "first-attempt")
    second_path = save_queued_recording("second", "second-attempt")
    factory = main.create_analysis_queue

    # Baut eine Queue auf, bei der die Rückgabe wartender Aufträge teilweise scheitert.
    def failing_factory():
        queue = factory()
        submit = queue.submit
        count = 0

        # Nimmt nur einen Teil der Aufträge an und simuliert anschließend den Übergabefehler.
        def partial_submit(recording_id, *, analysis_attempt_id):
            nonlocal count
            count += 1
            if count == 2:
                raise RuntimeError("Replay interrupted")
            return submit(recording_id, analysis_attempt_id=analysis_attempt_id)

        queue.submit = partial_submit
        return queue

    monkeypatch.setattr(main, "create_analysis_queue", failing_factory)
    with pytest.raises(RuntimeError, match="Replay interrupted"):
        with TestClient(main.app):
            pytest.fail("Replay should fail")
    assert main.app.state.analysis_queue is None
    # The first job may already have finished, or may still be durably queued.
    assert get_recording(config.DB_PATH, "first")["status"] in ("done", "queued")
    row = get_recording(config.DB_PATH, "second")
    assert row["status"] == "queued"
    assert row["current_analysis_attempt_id"] == "second-attempt"
    assert paths in ([], [first_path])
    monkeypatch.setattr(main, "create_analysis_queue", factory)
    with TestClient(main.app):
        wait_for_analysis("first")
        wait_for_analysis("second")
    assert paths == [first_path, second_path]
    assert get_recording(config.DB_PATH, "second")["last_completed_analysis_attempt_id"] == "second-attempt"
    loader.assert_not_called()
