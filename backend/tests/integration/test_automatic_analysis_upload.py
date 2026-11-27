# Prüft, wie ein erfolgreicher WAV-Upload den Analyseauftrag auslöst und Queuefehler
# behandelt.

import io
import wave
from pathlib import Path
from unittest.mock import Mock
from uuid import UUID

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.api import recordings
from tests.analysis_examples import analysis_result

from app.repositories.detection_repository import list_detections
from app.repositories.recording_repository import get_recording
from app.workers.analysis_queue import AnalysisQueue


# Erzeugt die Bytes einer kleinen gültigen WAV für den Upload.
def create_wav():
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(16000)
        audio.writeframes(b"\x00\x00" * 1600)
    return buffer.getvalue()


# Ersetzt die laufende Queue durch ein im Test beobachtbares Gegenstück.
@pytest.fixture
def mock_queue(prepared_database, monkeypatch):
    queue = Mock(spec=AnalysisQueue)
    queue.submit.return_value = True
    monkeypatch.setattr(main.app.state, "analysis_queue", queue, raising=False)
    return queue


# Sendet Testdaten als WAV-Formularfeld an die Uploadroute.
def upload(client, content=None):
    return client.post(
        "/recordings",
        files={"file": ("forest.wav", create_wav() if content is None else content, "audio/wav")},
    )


# Der simulierte Queue-Aufruf ist ein Beobachtungspunkt. In diesem Moment müssen
# sowohl die WAV als auch ihr Datensatz bereits für den Worker lesbar sein.
def test_upload_enqueues_only_after_file_and_metadata_are_saved(mock_queue):
    wav = create_wav()

    # Kontrolliert bei der Übergabe an die Queue die bereits gespeicherte WAV und ihren
    # Datensatz.
    def accept(recording_id, *, analysis_attempt_id):
        recording = get_recording(config.DB_PATH, recording_id)
        assert recording is not None
        assert recording["status"] == "queued"
        assert recording["current_analysis_attempt_id"] == analysis_attempt_id
        assert (config.UPLOAD_DIR / recording["file_path"]).read_bytes() == wav
        assert str(UUID(analysis_attempt_id)) == analysis_attempt_id
        return True

    mock_queue.submit.side_effect = accept
    response = upload(TestClient(main.app), wav)

    assert response.status_code == 201
    data = response.json()
    assert data["status"] == "uploaded"
    assert data["analysis_status"] == "queued"
    assert "analysis_error" not in data
    mock_queue.submit.assert_called_once_with(
        data["id"],
        analysis_attempt_id=data["analysis_attempt_id"],
    )


# Prüft, dass bei einem Queuefehler der Upload erhalten bleibt und kein Start bestätigt wird.
@pytest.mark.parametrize(("failure", "analysis_error"), [
    ("missing", "Analysewarteschlange nicht verfügbar"),
    ("stopped", "Analysewarteschlange nicht verfügbar"),
    ("rejected", "Analyseauftrag bereits eingereiht"),
])
def test_queue_failure_preserves_upload_and_reports_no_analysis_attempt(
    failure, analysis_error, mock_queue, monkeypatch
):
    if failure == "missing":
        monkeypatch.setattr(main.app.state, "analysis_queue", None)
    elif failure == "stopped":
        mock_queue.submit.side_effect = RuntimeError("Queue stopped")
    else:
        mock_queue.submit.return_value = False

    response = upload(TestClient(main.app))

    assert response.status_code == 201
    data = response.json()
    assert data["status"] == "uploaded"
    assert data["analysis_status"] == "not_queued"
    assert data["analysis_attempt_id"] is None
    assert data["analysis_error"] == analysis_error
    recording = get_recording(config.DB_PATH, data["id"])
    assert recording["status"] == "uploaded"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None
    assert (config.UPLOAD_DIR / recording["file_path"]).read_bytes() == create_wav()


# Prüft, dass ein abgelehnter Upload keinen Analyseauftrag auslöst.
@pytest.mark.parametrize("failure", ["invalid", "too_large"])
def test_rejected_upload_does_not_enqueue_analysis(failure, mock_queue, monkeypatch):
    if failure == "invalid":
        content = b"not a WAV"
        expected_status = 400
    else:
        content = create_wav()
        monkeypatch.setattr(config, "MAX_UPLOAD_BYTES", len(content) - 1)
        expected_status = 413

    response = upload(TestClient(main.app), content)

    assert response.status_code == expected_status
    mock_queue.submit.assert_not_called()
    assert list(config.UPLOAD_DIR.glob("*.wav")) == []


# Prüft, dass nach einem Datenbankfehler weder eine verwaiste WAV noch ein Auftrag zurückbleibt.
def test_database_failure_removes_file_and_does_not_enqueue(mock_queue, monkeypatch):
    monkeypatch.setattr(recordings, "create_recording", Mock(side_effect=OSError("DB failed")))

    response = upload(TestClient(main.app, raise_server_exceptions=False))

    assert response.status_code == 500
    mock_queue.submit.assert_not_called()
    assert list(config.UPLOAD_DIR.glob("*.wav")) == []


# Verfolgt den automatischen Analyseauftrag vom Upload bis zu den gespeicherten Treffern.
def test_upload_automatically_processes_and_saves_results(monkeypatch, wait_for_analysis):
    expected_detections = [{
        "species_name": "Erithacus rubecula_European Robin",
        "start_seconds": 0.0,
        "end_seconds": 0.1,
        "confidence": 0.91,
    }]
    analyzed_paths = []

    # Merkt sich den analysierten Dateipfad und liefert die erwarteten Testtreffer.
    def analyze(self, audio_path):
        analyzed_paths.append(audio_path)
        return analysis_result(expected_detections)

    monkeypatch.setattr(main.ProcessBirdNETService, "analyze", analyze)
    loader = Mock(side_effect=AssertionError("Real BirdNET must not load"))
    monkeypatch.setattr(main.ProcessBirdNETService, "_start", loader)

    with TestClient(main.app) as client:
        response = upload(client)
        assert response.status_code == 201
        data = response.json()
        assert data["analysis_status"] == "queued"
        wait_for_analysis(data["id"])

    # Completion is awaited explicitly before stopping the application.
    recording = get_recording(config.DB_PATH, data["id"])
    assert recording["status"] == "done"
    assert recording["last_completed_analysis_attempt_id"] == data["analysis_attempt_id"]
    assert analyzed_paths == [(config.UPLOAD_DIR / recording["file_path"])]
    assert list_detections(config.DB_PATH, data["id"]) == expected_detections
    loader.assert_not_called()
