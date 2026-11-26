import sqlite3
from importlib.metadata import version
from pathlib import Path
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.repositories.analysis_job_repository import request_recording_analysis
from app.repositories.recording_repository import create_recording, initialize_database
from app.services.birdnet.birdnet_service import BirdNETService
from app.services.birdnet.process_birdnet_service import ProcessBirdNETService
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.workers.analysis_worker import AnalysisWorker


# Das Ersatzmodell liefert nachvollziehbare Modellangaben. Nach einem Neustart
# müssen sich dieselben Einstellungen auch bei einer Analyse mit null Treffern lesen lassen.
class Model:
    def predict(self, path, **settings):
        Path(path).with_suffix(".threshold").write_text(str(settings["default_confidence_threshold"]))
        return self

    model_version = "test-model-7"
    segment_duration_s = 3.0

    def to_csv(self, path):
        Path(path).write_text("start_time,end_time,species_name,confidence\n")


def load_test_model():
    return BirdNETService(Model())


def test_success_without_detections_preserves_child_settings_after_restart():
    config.UPLOAD_DIR.mkdir()
    create_recording(config.DB_PATH, "one", "one.wav", Path("one.wav"))
    request_recording_analysis(config.DB_PATH, "one", "attempt")
    inference = ProcessBirdNETService(service_factory=load_test_model)
    service = RecordingAnalysisService(inference, config.DB_PATH, config.UPLOAD_DIR)
    try:
        assert AnalysisWorker(service, config.DB_PATH).process_recording("one", analysis_attempt_id="attempt") == 0
    finally:
        inference.close()

    initialize_database(config.DB_PATH)
    client = TestClient(main.app)
    result = client.get("/recordings/one/detections").json()
    provenance = result["analysis_provenance"]
    assert result["results_state"] == "current"
    assert result["detections"] == []
    assert result["last_successful_analysis_at"]
    assert provenance["model_id"] == "birdnet/acoustic"
    assert provenance["model_version"] == "test-model-7"
    assert provenance["package_version"] == version("birdnet")
    assert provenance["settings"]["segment_duration_s"] == 3.0
    assert provenance["settings"]["top_k"] == 5
    threshold = float((config.UPLOAD_DIR / "one.threshold").read_text())
    assert provenance["settings"]["default_confidence_threshold"] == threshold == 0.1

    # Bereits früher eingereihter Altauftrag: sein Fehler darf den Erfolg nicht verändern.
    with sqlite3.connect(config.DB_PATH) as db:
        db.execute("UPDATE recordings SET status='queued', current_analysis_attempt_id='later'")
    broken = Mock()
    broken.analyze_recording.side_effect = RuntimeError("inference error")
    with pytest.raises(RuntimeError):
        AnalysisWorker(broken, config.DB_PATH).process_recording("one", analysis_attempt_id="later")
    previous = client.get("/recordings/one/detections").json()
    assert previous["results_state"] == "previous"
    assert previous["analysis_provenance"] == provenance
    assert previous["last_successful_analysis_at"] == result["last_successful_analysis_at"]


def test_migrate_existing_success_leaves_unknown_provenance():
    with sqlite3.connect(config.DB_PATH) as db:
        db.execute("CREATE TABLE recordings (id TEXT PRIMARY KEY, filename TEXT, file_path TEXT, "
                   "status TEXT, uploaded_at TEXT, last_successful_analysis_at TEXT)")
        db.execute("INSERT INTO recordings VALUES ('old','old.wav','old.wav','done','upload','success')")
    initialize_database(config.DB_PATH)
    initialize_database(config.DB_PATH)
    result = TestClient(main.app).get("/recordings/old/detections").json()
    assert result["analysis_provenance"] is None
    assert result["last_successful_analysis_at"] == "success"
