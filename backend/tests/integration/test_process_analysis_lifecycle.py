# Prüft Zeitlimit und Herunterfahren des Inferenzprozesses im Zusammenspiel mit Worker
# und SQLite.

from contextlib import closing
import os
import sqlite3
import time
from threading import Event

import pytest
from fastapi.testclient import TestClient

from app import config, main
from tests.analysis_examples import analysis_result

from app.repositories.analysis_job_repository import request_recording_analysis, recover_analysis_jobs
from app.repositories.detection_repository import create_detection, list_detections
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database
from app.services.birdnet.process_birdnet_service import ProcessBirdNETService
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.services.backend_lock import backend_instance_lock
from app.workers.analysis_queue import AnalysisQueue
from app.workers.analysis_worker import AnalysisWorker


# Simuliert eine blockierende Analyse, gefolgt von einem regulären Ergebnis.
class ControlledAudioService:
    # Verzögert die Analyse der ersten Testaufnahme und liefert für die nächste bekannte
    # Treffer.
    def analyze(self, path):
        if path.stem == "a":
            path.with_suffix(".started").write_text(str(os.getpid()))
            time.sleep(300)
        return analysis_result([{"species_name": "new result", "start_seconds": 0.0,
                 "end_seconds": 1.0, "confidence": 0.9}])


# Wartet mit Zeitgrenze, bis die erwartete Bedingung im Hintergrund erfüllt ist.
def wait_for(predicate, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.02)
    assert predicate(), "Expected database state was not reached"


# Baut eine echte Queue mit steuerbarem Kindprozess und den Zeitlimits des Tests.
def queue_for(db, timeout):
    inference = ProcessBirdNETService(service_factory=ControlledAudioService, timeout_seconds=timeout)
    worker = AnalysisWorker(RecordingAnalysisService(inference, db, db.parent), db)
    return AnalysisQueue(worker, cancel=inference.cancel, close=inference.close,
                         shutdown_grace_seconds=0.05, shutdown_timeout_seconds=5)


# Bereitet zwei Analyseaufträge und das frühere Ergebnis der ersten Aufnahme vor.
def saved_jobs(tmp_path):
    db = tmp_path / "test.db"
    migrate_database(db)
    create_recording(db, "a", "a.wav", tmp_path / "a.wav")
    create_recording(db, "b", "b.wav", tmp_path / "b.wav")
    create_detection(db, "a", "previous result", 0, 1, 0.8)
    with closing(sqlite3.connect(db)) as connection:
        connection.execute("UPDATE recordings SET status='failed', last_successful_analysis_at='previous' WHERE id='a'")
        connection.commit()
    assert request_recording_analysis(db, "a", "attempt-a", reanalyze=True) == "failed"
    assert request_recording_analysis(db, "b", "attempt-b") == "uploaded"
    return db


# Aufnahme a hält den Kindprozess absichtlich auf. Am Ergebnis von b zeigt sich,
# ob die Warteschlange nach dem erzwungenen Abbruch weiterarbeiten kann.
def test_timeout_preserves_previous_results_and_processes_next_job(tmp_path):
    db = saved_jobs(tmp_path)
    queue = queue_for(db, timeout=2)
    queue.start()
    try:
        queue.submit("a", analysis_attempt_id="attempt-a")
        queue.submit("b", analysis_attempt_id="attempt-b")
        wait_for(lambda: get_recording(db, "b")["status"] == "done")
        row = get_recording(db, "a")
        assert row["status"] == "failed"
        assert row["last_completed_analysis_attempt_id"] == "attempt-a"
        assert row["current_analysis_attempt_id"] is None
        assert row["last_successful_analysis_at"] == "previous"
        assert list_detections(db, "a")[0]["species_name"] == "previous result"
        assert get_recording(db, "b")["last_completed_analysis_attempt_id"] == "attempt-b"
    finally:
        queue.stop()


# Prüft, dass ein beim Herunterfahren wartender Versuch nach dem Neustart abgearbeitet wird.
def test_shutdown_preserves_waiting_attempt_for_restart(tmp_path):
    db = saved_jobs(tmp_path)
    queue = queue_for(db, timeout=60)
    queue.start()
    try:
        queue.submit("a", analysis_attempt_id="attempt-a")
        wait_for(lambda: (tmp_path / "a.started").exists())
        queue.submit("b", analysis_attempt_id="attempt-b")
    finally:
        queue.stop()
    assert get_recording(db, "a")["status"] == "failed"
    assert list_detections(db, "a")[0]["species_name"] == "previous result"
    assert get_recording(db, "b")["status"] == "queued"
    jobs = recover_analysis_jobs(db)
    assert jobs == [{"recording_id": "b", "analysis_attempt_id": "attempt-b"}]
    restarted = queue_for(db, timeout=5)
    restarted.start()
    try:
        for job in jobs:
            restarted.submit(**job)
        wait_for(lambda: get_recording(db, "b")["status"] == "done")
        assert get_recording(db, "b")["last_completed_analysis_attempt_id"] == "attempt-b"
    finally:
        restarted.stop()


# Prüft, ob die Queue den abbrechbaren Kindprozess mit der konfigurierten Frist verwendet.
def test_application_factory_uses_cancellable_process_and_configured_deadline(monkeypatch):
    monkeypatch.setenv("SILVANUS_ANALYSIS_TIMEOUT_SECONDS", "1.5")
    queue = main.create_analysis_queue()
    inference = queue.worker.analysis_service.birdnet_service
    assert isinstance(inference, ProcessBirdNETService)
    assert inference.timeout_seconds == 1.5
    assert inference.process_id is None


# Prüft, dass ein ungültiges Zeitlimit bereits beim Aufbau der Queue auffällt.
@pytest.mark.parametrize("value", ["0", "-1", "nan", "inf", "invalid"])
def test_invalid_deadline_fails_at_startup_before_model_loading(monkeypatch, value):
    monkeypatch.setenv("SILVANUS_ANALYSIS_TIMEOUT_SECONDS", value)
    with pytest.raises(ValueError):
        main.create_analysis_queue()


# Prüft, dass die Datenbanksperre nach verspätetem Shutdown bis zum tatsächlichen Worker-Ende
# gilt.
def test_failed_shutdown_keeps_database_locked_until_writer_exits(monkeypatch):
    entered, release = Event(), Event()

    class StuckWorker:
        # Hält den Testworker am Leben, bis der Test seinen Abschluss ausdrücklich zulässt.
        def process_recording(self, *args, **kwargs):
            entered.set()
            release.wait(10)

    queue = AnalysisQueue(StuckWorker(), shutdown_grace_seconds=0.01, shutdown_timeout_seconds=0.01)
    monkeypatch.setattr(main, "create_analysis_queue", lambda: queue)
    try:
        with pytest.raises(RuntimeError, match="beendet"):
            with TestClient(main.app):
                queue.submit("a", analysis_attempt_id="a1")
                assert entered.wait(2)
        with pytest.raises(RuntimeError, match="bereits"):
            with backend_instance_lock(config.DB_PATH):
                pass
        release.set()

        # Prüft durch einen Sperrversuch, ob die Datenbank wieder freigegeben ist.
        def lock_is_available():
            try:
                with backend_instance_lock(config.DB_PATH):
                    return True
            except RuntimeError:
                return False

        wait_for(lock_is_available)
    finally:
        release.set()
        queue._thread.join(timeout=2)
        queue.stop()
