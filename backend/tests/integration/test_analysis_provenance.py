# Prüft, welche Modell- und Einstellungsdaten trefferlose Analysen und ältere Datensätze
# liefern.

import sqlite3
from importlib.metadata import version
from pathlib import Path
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.repositories.analysis_job_repository import request_recording_analysis
from app.repositories.recording_repository import create_recording
from app.repositories.schema_migrations import migrate_database
from app.services.birdnet.birdnet_service import BirdNETService
from app.services.birdnet.process_birdnet_service import AnalysisProcessError, ProcessBirdNETService
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.workers.analysis_worker import AnalysisWorker


# Das Ersatzmodell liefert nachvollziehbare Modellangaben. Nach einem Neustart
# müssen sich dieselben Einstellungen auch bei einer Analyse mit null Treffern lesen lassen.
# Ersetzt BirdNET durch ein Modell mit fester Version und trefferloser Ausgabe.
class Model:
    # Zeichnet die verwendete Konfidenzschwelle des Testmodells für den späteren Vergleich auf.
    def predict(self, path, **settings):
        Path(path).with_suffix(".threshold").write_text(str(settings["default_confidence_threshold"]))
        return self

    model_version = "test-model-7"
    segment_duration_s = 3.0

    # Schreibt einen gültigen CSV-Kopf als Vorhersage ohne Treffer.
    def to_csv(self, path):
        Path(path).write_text("start_time,end_time,species_name,confidence\n")


# Erzeugt den BirdNET-Dienst mit dem für diesen Test festgelegten Ersatzmodell.
def load_test_model():
    return BirdNETService(Model())


class ModelWithInvalidDetection(Model):
    def to_csv(self, path):
        Path(path).write_text(
            "start_time,end_time,species_name,confidence\n"
            "00:00:00.00,00:00:03.00,Turdus merula_Common Blackbird,0.92\n"
            "00:00:03.00,00:00:06.00,,0.78\n",
            encoding="utf-8",
        )


def load_model_with_invalid_detection():
    return BirdNETService(ModelWithInvalidDetection())


def test_invalid_csv_detection_fails_before_saving_results(prepared_database):
    config.UPLOAD_DIR.mkdir()
    create_recording(config.DB_PATH, "one", "one.wav", Path("one.wav"))
    request_recording_analysis(config.DB_PATH, "one", "attempt")
    inference = ProcessBirdNETService(service_factory=load_model_with_invalid_detection)
    service = RecordingAnalysisService(inference, config.DB_PATH, config.UPLOAD_DIR)
    try:
        with pytest.raises(AnalysisProcessError, match="Zeile 3.*Artname"):
            AnalysisWorker(service, config.DB_PATH).process_recording(
                "one", analysis_attempt_id="attempt"
            )
    finally:
        inference.close()

    response = TestClient(main.app).get("/recordings/one/detections")
    assert response.status_code == 200
    result = response.json()
    assert result["status"] == "failed"
    assert result["results_state"] == "none"
    assert result["last_successful_analysis_at"] is None
    assert result["detections"] == []


# Prüft, dass eine erfolgreiche leere Analyse ihre ursprünglichen Einstellungen über einen
# Neustart behält.
def test_success_without_detections_preserves_child_settings_after_restart(prepared_database):
    config.UPLOAD_DIR.mkdir()
    create_recording(config.DB_PATH, "one", "one.wav", Path("one.wav"))
    request_recording_analysis(config.DB_PATH, "one", "attempt")
    inference = ProcessBirdNETService(service_factory=load_test_model)
    service = RecordingAnalysisService(inference, config.DB_PATH, config.UPLOAD_DIR)
    try:
        assert AnalysisWorker(service, config.DB_PATH).process_recording("one", analysis_attempt_id="attempt") == 0
    finally:
        inference.close()

    migrate_database(config.DB_PATH)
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


# Prüft, dass die Migration für alte Ergebnisse keine unbekannten Modellangaben erfindet.
def test_migrate_existing_success_leaves_unknown_provenance():
    with sqlite3.connect(config.DB_PATH) as db:
        db.execute("CREATE TABLE recordings (id TEXT PRIMARY KEY, filename TEXT, file_path TEXT, "
                   "status TEXT, uploaded_at TEXT, last_successful_analysis_at TEXT)")
        db.execute("INSERT INTO recordings VALUES ('old','old.wav','old.wav','done','upload','success')")
    migrate_database(config.DB_PATH)
    migrate_database(config.DB_PATH)
    result = TestClient(main.app).get("/recordings/old/detections").json()
    assert result["analysis_provenance"] is None
    assert result["last_successful_analysis_at"] == "success"
