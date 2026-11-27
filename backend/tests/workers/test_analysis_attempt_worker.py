# Prüft, ob der Worker bei Erfolg und Fehler die zugehörige Versuchskennung speichert.

import pytest

from tests.analysis_examples import analysis_result

from app.repositories.analysis_job_repository import request_recording_analysis
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database
from app.workers.analysis_worker import AnalysisWorker


# Die Aufnahme-ID bleibt auch bei Wiederholungen gleich. Geprüft wird hier
# deshalb ausdrücklich die Versuchs-ID, die der Worker beim Abschluss speichert.
def test_worker_saves_attempt_id_after_success(tmp_path):
    db_path = tmp_path / "worker_attempt.sqlite"
    migrate_database(db_path)
    create_recording(
        db_path=db_path,
        recording_id="recording-123",
        filename="forest.wav",
        file_path=tmp_path / "forest.wav",
    )
    assert request_recording_analysis(
        db_path, "recording-123", "attempt-2"
    ) == "uploaded"

    class FakeAnalysisService:
        # Liefert den kontrollierten Erfolg für den zu prüfenden Analyseversuch.
        def analyze_recording(self, recording_id):
            assert recording_id == "recording-123"
            recording = get_recording(db_path, recording_id)
            assert recording["status"] == "processing"
            assert recording["current_analysis_attempt_id"] == "attempt-2"
            return analysis_result([])

    worker = AnalysisWorker(analysis_service=FakeAnalysisService(), db_path=db_path)

    saved_count = worker.process_recording(
        "recording-123", analysis_attempt_id="attempt-2"
    )

    assert saved_count == 0
    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "done"
    assert recording["last_completed_analysis_attempt_id"] == "attempt-2"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None


# Prüft, dass der Worker auch bei einem Fehler die abgeschlossene Versuchs-ID speichert.
def test_worker_saves_attempt_id_after_failure(tmp_path):
    db_path = tmp_path / "failed_worker_attempt.sqlite"
    migrate_database(db_path)
    create_recording(
        db_path=db_path,
        recording_id="recording-456",
        filename="forest.wav",
        file_path=tmp_path / "forest.wav",
    )
    assert request_recording_analysis(
        db_path, "recording-456", "attempt-3"
    ) == "uploaded"

    class FailingAnalysisService:
        # Löst den simulierten Analysefehler für die Abschlussprüfung aus.
        def analyze_recording(self, recording_id):
            assert recording_id == "recording-456"
            recording = get_recording(db_path, recording_id)
            assert recording["status"] == "processing"
            assert recording["current_analysis_attempt_id"] == "attempt-3"
            raise RuntimeError("BirdNET-Analyse fehlgeschlagen")

    worker = AnalysisWorker(analysis_service=FailingAnalysisService(), db_path=db_path)

    with pytest.raises(RuntimeError, match="BirdNET-Analyse fehlgeschlagen"):
        worker.process_recording("recording-456", analysis_attempt_id="attempt-3")

    recording = get_recording(db_path, "recording-456")
    assert recording["status"] == "failed"
    assert recording["last_completed_analysis_attempt_id"] == "attempt-3"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None
    assert recording["last_successful_analysis_at"] is None
