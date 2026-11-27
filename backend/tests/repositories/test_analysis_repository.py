# Prüft, ob Treffer, Status und Zeitpunkt beim Analyseabschluss gemeinsam gespeichert
# werden.

import sqlite3
from datetime import datetime

import pytest

from tests.analysis_examples import TEST_PROVENANCE

from app.repositories.analysis_job_repository import (
    claim_queued_analysis,
    request_recording_analysis,
)
from app.repositories.analysis_repository import complete_recording_analysis
from app.repositories.detection_repository import create_detection, list_detections
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database


OLD_TIMESTAMP = "2026-10-18T12:00:00+00:00"
OLD_DETECTION = {
    "species_name": "Buteo buteo_Common Buzzard",
    "start_seconds": 0.0,
    "end_seconds": 3.0,
    "confidence": 0.93,
}


def prepare_running_reanalysis(db_path):
    """Fehlgeschlagenen Altbestand mit früheren Ergebnissen erneut anfordern."""
    migrate_database(db_path)
    create_recording(
        db_path=db_path,
        recording_id="recording-123",
        filename="birds.wav",
        file_path=db_path.parent / "birds.wav",
    )
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            UPDATE recordings
            SET status = 'failed', last_successful_analysis_at = ?,
                last_completed_analysis_attempt_id = ?
            WHERE id = ?
            """,
            (OLD_TIMESTAMP, "attempt-1", "recording-123"),
        )
    create_detection(db_path, "recording-123", **OLD_DETECTION)

    assert request_recording_analysis(
        db_path, "recording-123", "attempt-2", reanalyze=True
    ) == "failed"
    assert claim_queued_analysis(db_path, "recording-123", "attempt-2") is True


# Ein erfolgreicher Abschluss umfasst Treffer, Zeitstempel und Aufnahmestatus.
# Der Test liest alle drei nach dem gemeinsamen Speichern wieder aus.
def test_complete_analysis_updates_results_status_and_timestamp(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    prepare_running_reanalysis(db_path)
    new_detections = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        },
        {
            "species_name": "Garrulus glandarius_Eurasian Jay",
            "start_seconds": 6.0,
            "end_seconds": 9.0,
            "confidence": 0.85,
        },
    ]

    saved_count = complete_recording_analysis(
        provenance=TEST_PROVENANCE,
        db_path=db_path,
        recording_id="recording-123",
        detections=new_detections,
        analysis_attempt_id="attempt-2",
    )

    assert saved_count == 2
    assert list_detections(db_path, "recording-123") == new_detections
    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "done"
    assert recording["last_completed_analysis_attempt_id"] == "attempt-2"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None
    completed_at = datetime.fromisoformat(recording["last_successful_analysis_at"])
    assert completed_at.tzinfo is not None
    assert completed_at > datetime.fromisoformat(OLD_TIMESTAMP)


# Prüft, dass ein Fehler beim Abschluss weder Teilergebnisse noch einen falschen Erfolgsstatus
# hinterlässt.
def test_complete_analysis_rolls_back_on_error(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    prepare_running_reanalysis(db_path)
    recording_before = get_recording(db_path, "recording-123")
    new_detections = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        },
        {
            "species_name": None,
            "start_seconds": 6.0,
            "end_seconds": 9.0,
            "confidence": 0.85,
        },
    ]

    with pytest.raises(sqlite3.IntegrityError):
        complete_recording_analysis(
            provenance=TEST_PROVENANCE,
            db_path=db_path,
            recording_id="recording-123",
            detections=new_detections,
            analysis_attempt_id="attempt-2",
        )

    assert list_detections(db_path, "recording-123") == [OLD_DETECTION]
    # Auch aktueller Auftrag, Wartedatum und vorherige Abschlusskennung
    # müssen nach dem Rollback unverändert vorliegen.
    assert get_recording(db_path, "recording-123") == recording_before


# Prüft, dass sich eine Analyse auch ohne Treffer erfolgreich abschließen lässt.
def test_complete_analysis_with_no_detections(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    prepare_running_reanalysis(db_path)

    saved_count = complete_recording_analysis(
        provenance=TEST_PROVENANCE,
        db_path=db_path,
        recording_id="recording-123",
        detections=[],
        analysis_attempt_id="attempt-2",
    )

    assert saved_count == 0
    assert list_detections(db_path, "recording-123") == []
    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "done"
    assert recording["last_completed_analysis_attempt_id"] == "attempt-2"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None
    completed_at = datetime.fromisoformat(recording["last_successful_analysis_at"])
    assert completed_at.tzinfo is not None
    assert completed_at > datetime.fromisoformat(OLD_TIMESTAMP)


# Prüft, dass ein Abschluss nur für eine aktuell laufende Analyse zulässig ist.
@pytest.mark.parametrize("initial_status", ["uploaded", "queued", "done", "failed"])
def test_complete_analysis_rejects_invalid_status(tmp_path, initial_status):
    db_path = tmp_path / "silvanus-test.db"
    prepare_running_reanalysis(db_path)
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            "UPDATE recordings SET status = ? WHERE id = ?",
            (initial_status, "recording-123"),
        )
    recording_before = get_recording(db_path, "recording-123")

    with pytest.raises(ValueError):
        complete_recording_analysis(
            provenance=TEST_PROVENANCE,
            db_path=db_path,
            recording_id="recording-123",
            detections=[],
            analysis_attempt_id="attempt-2",
        )

    assert list_detections(db_path, "recording-123") == [OLD_DETECTION]
    assert get_recording(db_path, "recording-123") == recording_before


# Prüft, dass der Abschluss eines alten Versuchs den aktuellen Datenstand bewahrt.
def test_complete_analysis_rejects_stale_attempt_without_changes(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    prepare_running_reanalysis(db_path)
    recording_before = get_recording(db_path, "recording-123")

    with pytest.raises(ValueError):
        complete_recording_analysis(
            provenance=TEST_PROVENANCE,
            db_path=db_path,
            recording_id="recording-123",
            detections=[],
            analysis_attempt_id="attempt-1",
        )

    assert list_detections(db_path, "recording-123") == [OLD_DETECTION]
    assert get_recording(db_path, "recording-123") == recording_before
