# Prüft, ob die Versuchskennung beim erfolgreichen und fehlgeschlagenen Abschluss
# gespeichert wird.

from tests.analysis_examples import TEST_PROVENANCE

from app.repositories.analysis_job_repository import (
    claim_queued_analysis,
    fail_recording_analysis,
    request_recording_analysis,
)
from app.repositories.analysis_repository import complete_recording_analysis
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database


# Nach dem Abschluss verbindet die letzte Versuchs-ID den gespeicherten Status
# mit genau dem Auftrag, auf dessen Ende das Frontend wartet.
def test_successful_analysis_saves_attempt_id(tmp_path):
    db_path = tmp_path / "test.sqlite"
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
    assert claim_queued_analysis(db_path, "recording-123", "attempt-2") is True

    saved_count = complete_recording_analysis(
        provenance=TEST_PROVENANCE,
        db_path=db_path,
        recording_id="recording-123",
        detections=[],
        analysis_attempt_id="attempt-2",
    )

    assert saved_count == 0
    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "done"
    assert recording["last_completed_analysis_attempt_id"] == "attempt-2"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None
    assert recording["last_successful_analysis_at"] is not None


# Prüft, dass ein Fehlerabschluss die ID des betroffenen Versuchs festhält.
def test_failed_analysis_saves_attempt_id(tmp_path):
    db_path = tmp_path / "failed_analysis.sqlite"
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
    assert claim_queued_analysis(db_path, "recording-456", "attempt-3") is True

    finished = fail_recording_analysis(
        db_path=db_path,
        recording_id="recording-456",
        analysis_attempt_id="attempt-3",
    )

    assert finished is True
    recording = get_recording(db_path, "recording-456")
    assert recording["status"] == "failed"
    assert recording["last_completed_analysis_attempt_id"] == "attempt-3"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None
    assert recording["last_successful_analysis_at"] is None
