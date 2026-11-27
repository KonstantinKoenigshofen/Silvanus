# Prüft zulässige Statuswechsel von Aufnahmen und die Migration ihrer Analysemetadaten.

import sqlite3

import pytest

from tests.analysis_examples import TEST_PROVENANCE

from app.repositories.analysis_job_repository import (
    claim_queued_analysis,
    fail_recording_analysis,
    request_recording_analysis,
)
from app.repositories.analysis_repository import complete_recording_analysis
from app.repositories.recording_repository import (
    create_recording,
    get_recording,
)
from app.repositories.schema_migrations import migrate_database


# Legt eine Aufnahme mit einem vorgegebenen Status als Ausgangspunkt des Tests an.
def insert_recording_with_status(db_path, recording_id, status):
    migrate_database(db_path)
    create_recording(
        db_path=db_path,
        recording_id=recording_id,
        filename="birds.wav",
        file_path=db_path.parent / "birds.wav",
    )
    active = status in ("queued", "processing")
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            UPDATE recordings
            SET status = ?, current_analysis_attempt_id = ?, analysis_queued_at = ?
            WHERE id = ?
            """,
            (
                status,
                "attempt-2" if active else None,
                "2026-10-19T12:00:00+00:00" if active else None,
                recording_id,
            ),
        )


# Erst die Übernahme durch den Worker macht aus queued den Zustand processing.
# Die Prüfung vergleicht den gespeicherten Stand vor und nach diesem Übergang.
def test_claim_queued_recording_changes_status_to_processing(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", "uploaded")
    assert request_recording_analysis(
        db_path, "recording-123", "attempt-2"
    ) == "uploaded"
    queued = get_recording(db_path, "recording-123")
    assert queued["status"] == "queued"
    assert queued["current_analysis_attempt_id"] == "attempt-2"

    claimed = claim_queued_analysis(
        db_path=db_path,
        recording_id="recording-123",
        analysis_attempt_id="attempt-2",
    )

    assert claimed is True
    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "processing"
    assert recording["current_analysis_attempt_id"] == "attempt-2"
    assert recording["analysis_queued_at"] == queued["analysis_queued_at"]


# Prüft, dass ein bereits übernommener Auftrag kein zweites Mal beansprucht werden kann.
def test_recording_cannot_be_claimed_twice(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", "uploaded")
    assert request_recording_analysis(
        db_path, "recording-123", "attempt-2"
    ) == "uploaded"

    assert claim_queued_analysis(db_path, "recording-123", "attempt-2") is True
    assert claim_queued_analysis(db_path, "recording-123", "attempt-2") is False
    assert get_recording(db_path, "recording-123")["status"] == "processing"


# Prüft, dass die Übernahme einer unbekannten Aufnahme fehlschlägt.
def test_claim_unknown_recording_returns_false(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    assert claim_queued_analysis(db_path, "unknown-recording", "attempt-2") is False


# Prüft den Statuswechsel beim erfolgreichen Abschließen einer laufenden Analyse.
@pytest.mark.parametrize("final_status", ["done", "failed"])
def test_finish_recording_analysis(tmp_path, final_status):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", "uploaded")
    assert request_recording_analysis(
        db_path, "recording-123", "attempt-2"
    ) == "uploaded"
    assert claim_queued_analysis(db_path, "recording-123", "attempt-2") is True

    if final_status == "done":
        assert complete_recording_analysis(
            db_path, "recording-123", [], analysis_attempt_id="attempt-2", provenance=TEST_PROVENANCE
        ) == 0
    else:
        assert fail_recording_analysis(
            db_path, "recording-123", "attempt-2"
        ) is True

    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == final_status
    assert recording["last_completed_analysis_attempt_id"] == "attempt-2"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None


# Prüft, aus welchen Zuständen ein Versuch als fehlgeschlagen abgeschlossen werden darf.
@pytest.mark.parametrize("initial_status", ["uploaded", "queued", "done", "failed"])
def test_fail_rejects_invalid_status_transitions(tmp_path, initial_status):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", initial_status)
    recording_before = get_recording(db_path, "recording-123")

    assert fail_recording_analysis(
        db_path, "recording-123", "attempt-2"
    ) is False

    assert get_recording(db_path, "recording-123") == recording_before


# Prüft, dass eine verspätete Fehlermeldung den neueren Versuch nicht beendet.
def test_fail_rejects_stale_attempt(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", "processing")
    recording_before = get_recording(db_path, "recording-123")

    assert fail_recording_analysis(
        db_path, "recording-123", "attempt-1"
    ) is False

    assert get_recording(db_path, "recording-123") == recording_before


# Prüft den Rückgabewert eines Fehlerabschlusses für eine unbekannte Aufnahme.
def test_fail_unknown_recording_returns_false(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    assert fail_recording_analysis(db_path, "unknown-recording", "attempt-2") is False


# Prüft den Übergang einer fehlgeschlagenen Aufnahme in einen neuen wartenden Versuch.
@pytest.mark.parametrize("initial_status", ["failed"])
def test_request_recording_for_reanalysis(tmp_path, initial_status):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", initial_status)

    previous_status = request_recording_analysis(
        db_path=db_path,
        recording_id="recording-123",
        analysis_attempt_id="attempt-2",
        reanalyze=True,
    )

    assert previous_status == initial_status
    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "queued"
    assert recording["current_analysis_attempt_id"] == "attempt-2"
    assert recording["analysis_queued_at"] is not None
    # Der Worker benötigt keine erneute Zulassungsentscheidung.
    assert claim_queued_analysis(db_path, "recording-123", "attempt-2") is True


# Prüft, dass eine Wiederholung aus einem unzulässigen Ausgangszustand abgewiesen wird.
@pytest.mark.parametrize("initial_status", ["uploaded", "done", "queued", "processing"])
def test_reanalysis_rejects_invalid_initial_status(tmp_path, initial_status):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", initial_status)
    recording_before = get_recording(db_path, "recording-123")

    assert request_recording_analysis(
        db_path, "recording-123", "attempt-3", reanalyze=True
    ) is None

    assert get_recording(db_path, "recording-123") == recording_before


# Prüft, dass derselbe Folgeauftrag nicht zweimal angefordert werden kann.
def test_reanalysis_cannot_be_requested_twice(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    insert_recording_with_status(db_path, "recording-123", "failed")

    assert request_recording_analysis(
        db_path, "recording-123", "attempt-2", reanalyze=True
    ) == "failed"
    assert request_recording_analysis(
        db_path, "recording-123", "attempt-3", reanalyze=True
    ) is None

    recording = get_recording(db_path, "recording-123")
    assert recording["status"] == "queued"
    assert recording["current_analysis_attempt_id"] == "attempt-2"


# Prüft den Tabellenaufbau für die Metadaten eines Analyseversuchs.
def test_recordings_have_analysis_metadata_columns(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    with sqlite3.connect(db_path) as connection:
        columns = {
            row[1] for row in connection.execute("PRAGMA table_info(recordings)")
        }

    assert {
        "last_successful_analysis_at",
        "last_completed_analysis_attempt_id",
        "current_analysis_attempt_id",
        "analysis_queued_at",
    } <= columns


# Prüft die Nachrüstung alter Aufnahmedatensätze beim Einrichten der Datenbank.
def test_existing_recordings_are_migrated(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            CREATE TABLE recordings (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                file_path TEXT NOT NULL,
                status TEXT NOT NULL,
                uploaded_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path, status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                "recording-123",
                "birds.wav",
                "data/recordings/birds.wav",
                "uploaded",
                "2026-10-19T12:00:00+00:00",
            ),
        )

    migrate_database(db_path)
    # Wiederholter Start muss die Migration ebenfalls vertragen.
    migrate_database(db_path)

    with sqlite3.connect(db_path) as connection:
        result = connection.execute(
            """
            SELECT filename, status, uploaded_at, last_successful_analysis_at,
                   last_completed_analysis_attempt_id,
                   current_analysis_attempt_id, analysis_queued_at
            FROM recordings
            WHERE id = ?
            """,
            ("recording-123",),
        ).fetchone()

    assert result == (
        "birds.wav", "uploaded", "2026-10-19T12:00:00+00:00",
        None, None, None, None,
    )
