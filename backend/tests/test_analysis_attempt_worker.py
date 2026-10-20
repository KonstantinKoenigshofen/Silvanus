
import pytest
from app.repositories.recording_repository import (
    create_recording,
    get_recording,
)
from app.workers.analysis_worker import AnalysisWorker


def test_worker_saves_attempt_id_after_success(tmp_path):
    # Arrange: Aufnahme in SQLite anlegen
    db_path = tmp_path / "worker_attempt.sqlite"

    create_recording(
        db_path=db_path,
        recording_id="recording-123",
        filename="forest.wav",
        file_path=tmp_path / "forest.wav",
    )

    # BirdNET simulieren, damit wir nur
    # die Worker-Logik testen.
    class FakeAnalysisService:
        def analyze_recording(self, recording_id):
            assert recording_id == "recording-123"
            return []

    worker = AnalysisWorker(
        analysis_service=FakeAnalysisService(),
        db_path=db_path,
    )

    # Act: Worker verarbeitet den Analyseauftrag
    saved_count = worker.process_recording(
        "recording-123",
        analysis_attempt_id="attempt-2",
    )

    # Assert: Verarbeitung war erfolgreich
    assert saved_count == 0

    recording = get_recording(
        db_path=db_path,
        recording_id="recording-123",
    )

    assert recording is not None
    assert recording["status"] == "done"

    # Entscheidend:
    # Der Worker muss die Kennung an die
    # Datenbankfunktion weitergegeben haben.
    assert (
        recording["last_completed_analysis_attempt_id"]
        == "attempt-2"
    )



def test_worker_saves_attempt_id_after_failure(tmp_path):
    # Arrange: Aufnahme anlegen
    db_path = tmp_path / "failed_worker_attempt.sqlite"

    create_recording(
        db_path=db_path,
        recording_id="recording-456",
        filename="forest.wav",
        file_path=tmp_path / "forest.wav",
    )

    # BirdNET simuliert einen Fehler
    class FailingAnalysisService:
        def analyze_recording(self, recording_id):
            assert recording_id == "recording-456"
            raise RuntimeError("BirdNET-Analyse fehlgeschlagen")

    worker = AnalysisWorker(
        analysis_service=FailingAnalysisService(),
        db_path=db_path,
    )

    # Act: Analyse schlägt fehl.
    # Der ursprüngliche Fehler muss erhalten bleiben.
    with pytest.raises(
        RuntimeError,
        match="BirdNET-Analyse fehlgeschlagen",
    ):
        worker.process_recording(
            "recording-456",
            analysis_attempt_id="attempt-3",
        )

    # Assert: SQLite enthält den Fehlerstatus
    recording = get_recording(
        db_path=db_path,
        recording_id="recording-456",
    )

    assert recording is not None
    assert recording["status"] == "failed"

    # Entscheidend:
    # Auch dieser fehlgeschlagene Versuch
    # muss als abgeschlossen gespeichert werden.
    assert (
        recording["last_completed_analysis_attempt_id"]
        == "attempt-3"
    )

    # Es gab noch keine erfolgreiche Analyse.
    assert recording["last_successful_analysis_at"] is None
