# Prüft Statuswechsel, Versuchskennungen und Wiederaufnahme gespeicherter
# Analyseaufträge.

import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import datetime
from threading import Barrier

import pytest

from app.repositories.analysis_job_repository import (
    cancel_queued_analysis,
    claim_queued_analysis,
    fail_recording_analysis,
    recover_analysis_jobs,
    request_recording_analysis,
)
from app.repositories.recording_repository import (
    create_recording,
    get_recording,
    list_recordings,
)
from app.repositories.schema_migrations import migrate_database


# Legt eine Aufnahme im für den jeweiligen Auftrag benötigten Ausgangszustand an.
def make_recording(db_path, recording_id="recording-1", status="uploaded"):
    migrate_database(db_path)
    create_recording(db_path, recording_id, "birds.wav", db_path.parent / "birds.wav")
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            connection.execute(
                "UPDATE recordings SET status = ? WHERE id = ?",
                (status, recording_id),
            )


# Prüft, dass der Versuch schon vor der Übernahme durch den Worker in SQLite steht.
@pytest.mark.parametrize(
    "previous_status,reanalyze",
    [("uploaded", False), ("failed", True)],
)
# Die Zustandswechsel lassen sich allein an SQLite prüfen. Ein laufender
# BirdNET-Prozess ist für das Anfordern und Übernehmen eines Auftrags entbehrlich.
def test_request_persists_attempt_before_worker_starts(tmp_path, previous_status, reanalyze):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path, status=previous_status)

    previous = request_recording_analysis(
        db_path, "recording-1", "attempt-new", reanalyze=reanalyze,
    )

    assert previous == previous_status
    recording = get_recording(db_path, "recording-1")
    assert recording["status"] == "queued"
    assert recording["current_analysis_attempt_id"] == "attempt-new"
    assert datetime.fromisoformat(recording["analysis_queued_at"]).tzinfo is not None
    assert list_recordings(db_path)[0]["current_analysis_attempt_id"] == "attempt-new"


# Prüft, dass ein unzulässiger Start die vorhandenen Analysedaten bewahrt.
@pytest.mark.parametrize(
    "previous_status,reanalyze",
    [("done", False), ("done", True), ("failed", False), ("uploaded", True),
     ("queued", False), ("queued", True), ("processing", False), ("processing", True)],
)
def test_request_rejects_disallowed_status_without_changing_metadata(tmp_path, previous_status, reanalyze):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path, status=previous_status)
    before = get_recording(db_path, "recording-1")

    assert request_recording_analysis(
        db_path, "recording-1", "attempt-new", reanalyze=reanalyze,
    ) is None
    assert get_recording(db_path, "recording-1") == before
    assert request_recording_analysis(db_path, "missing", "attempt-new") is None


# Prüft, dass zwei gleichzeitige Anforderungen nur einen Versuch erfolgreich einreihen.
def test_concurrent_requests_accept_exactly_one_attempt(tmp_path):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path)
    ready = Barrier(2)

    # Fordert im konkurrierenden Test einen Analyseversuch für dieselbe Aufnahme an.
    def request(attempt_id):
        ready.wait(timeout=5)
        return attempt_id, request_recording_analysis(db_path, "recording-1", attempt_id)

    with ThreadPoolExecutor(max_workers=2) as executor:
        results = list(executor.map(request, ["attempt-a", "attempt-b"]))

    accepted = [attempt_id for attempt_id, previous in results if previous is not None]
    assert len(accepted) == 1
    assert get_recording(db_path, "recording-1")["current_analysis_attempt_id"] == accepted[0]


# Prüft die Rücknahme eines wartenden Auftrags anhand seiner eigenen Versuchs-ID.
@pytest.mark.parametrize(
    "previous_status,reanalyze",
    [("uploaded", False), ("failed", True)],
)
def test_cancellation_restores_only_the_same_queued_attempt(tmp_path, previous_status, reanalyze):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path, status=previous_status)
    before = get_recording(db_path, "recording-1")
    request_recording_analysis(db_path, "recording-1", "attempt-a", reanalyze=reanalyze)

    assert cancel_queued_analysis(db_path, "recording-1", "stale", previous_status) is False
    assert get_recording(db_path, "recording-1")["status"] == "queued"
    assert cancel_queued_analysis(db_path, "recording-1", "attempt-a", previous_status) is True
    assert get_recording(db_path, "recording-1") == before


# Prüft, dass die Rücknahme nach der Übernahme durch den Worker abgewiesen wird.
def test_cancellation_cannot_revert_a_claimed_attempt(tmp_path):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path)
    request_recording_analysis(db_path, "recording-1", "attempt-a")
    assert claim_queued_analysis(db_path, "recording-1", "attempt-a") is True
    before = get_recording(db_path, "recording-1")

    assert cancel_queued_analysis(db_path, "recording-1", "attempt-a", "uploaded") is False
    assert get_recording(db_path, "recording-1") == before


# Prüft, dass nur gültige frühere Aufnahmestatus wiederhergestellt werden dürfen.
@pytest.mark.parametrize("previous_status", ["queued", "processing", "invalid"])
def test_cancellation_rejects_invalid_previous_status(tmp_path, previous_status):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path)
    request_recording_analysis(db_path, "recording-1", "attempt-a")

    with pytest.raises(ValueError):
        cancel_queued_analysis(db_path, "recording-1", "attempt-a", previous_status)
    assert get_recording(db_path, "recording-1")["status"] == "queued"


# Prüft die Abweisung alter Versuchskennungen bei Übernahme und Fehlermeldung.
def test_claim_and_failure_reject_stale_attempt_ids(tmp_path):
    db_path = tmp_path / "jobs.db"
    make_recording(db_path)
    request_recording_analysis(db_path, "recording-1", "attempt-a")

    assert claim_queued_analysis(db_path, "recording-1", "stale") is False
    assert fail_recording_analysis(db_path, "recording-1", "attempt-a") is False
    assert claim_queued_analysis(db_path, "recording-1", "attempt-a") is True
    before = get_recording(db_path, "recording-1")
    assert claim_queued_analysis(db_path, "recording-1", "attempt-a") is False
    assert fail_recording_analysis(db_path, "recording-1", "stale") is False
    assert get_recording(db_path, "recording-1") == before

    assert fail_recording_analysis(db_path, "recording-1", "attempt-a") is True
    failed = get_recording(db_path, "recording-1")
    assert failed["status"] == "failed"
    assert failed["last_completed_analysis_attempt_id"] == "attempt-a"
    assert failed["current_analysis_attempt_id"] is None
    assert failed["analysis_queued_at"] is None


# Prüft, welche unterbrochenen Versuche beim Neustart scheitern und welche in Reihenfolge
# zurückkehren.
def test_restart_recovers_interrupted_jobs_and_replays_durable_queue_in_order(tmp_path):
    db_path = tmp_path / "jobs.db"
    for recording_id, status in [
        ("queued-later", "uploaded"), ("queued-first", "uploaded"),
        ("interrupted", "failed"), ("legacy", "processing"),
        ("broken-queue", "queued"), ("idle", "uploaded"), ("finished", "done"),
    ]:
        make_recording(db_path, recording_id, status)
    request_recording_analysis(db_path, "queued-later", "attempt-later")
    request_recording_analysis(db_path, "queued-first", "attempt-first")
    request_recording_analysis(db_path, "interrupted", "attempt-interrupted", reanalyze=True)
    claim_queued_analysis(db_path, "interrupted", "attempt-interrupted")
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            connection.execute(
                "UPDATE recordings SET analysis_queued_at = ? WHERE id = ?",
                ("2026-10-23T10:00:02+00:00", "queued-later"),
            )
            connection.execute(
                "UPDATE recordings SET analysis_queued_at = ? WHERE id = ?",
                ("2026-10-23T10:00:01+00:00", "queued-first"),
            )
            connection.execute(
                "UPDATE recordings SET last_successful_analysis_at = ?, last_completed_analysis_attempt_id = ? WHERE id IN ('interrupted','legacy')",
                ("2026-10-20T10:00:00+00:00", "attempt-old"),
            )
            connection.execute(
                "INSERT INTO detections VALUES (?, ?, ?, ?, ?, ?)",
                ("old-detection", "interrupted", "Robin", 0.0, 3.0, 0.9),
            )

    # Also covers a crash after committing queued but before submitting to RAM.
    replay = recover_analysis_jobs(db_path)

    assert replay == [
        {"recording_id": "queued-first", "analysis_attempt_id": "attempt-first"},
        {"recording_id": "queued-later", "analysis_attempt_id": "attempt-later"},
    ]
    interrupted = get_recording(db_path, "interrupted")
    assert interrupted["status"] == "failed"
    assert interrupted["last_completed_analysis_attempt_id"] == "attempt-interrupted"
    assert interrupted["last_successful_analysis_at"] == "2026-10-20T10:00:00+00:00"
    assert interrupted["current_analysis_attempt_id"] is None
    assert interrupted["analysis_queued_at"] is None
    legacy = get_recording(db_path, "legacy")
    assert legacy["status"] == "failed"
    assert legacy["last_completed_analysis_attempt_id"] == "attempt-old"
    assert get_recording(db_path, "broken-queue")["status"] == "failed"
    assert get_recording(db_path, "idle")["status"] == "uploaded"
    assert get_recording(db_path, "finished")["status"] == "done"
    with closing(sqlite3.connect(db_path)) as connection:
        assert connection.execute("SELECT count(*) FROM detections").fetchone()[0] == 1
    assert recover_analysis_jobs(db_path) == replay
    assert get_recording(db_path, "interrupted") == interrupted


# Prüft die Erweiterung alter Tabellen um Auftragsfelder bei Erhalt ihrer Ergebnisse.
def test_existing_database_gets_nullable_job_columns_without_changing_results(tmp_path):
    db_path = tmp_path / "legacy.db"
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            connection.execute(
                "CREATE TABLE recordings (id TEXT PRIMARY KEY, filename TEXT NOT NULL, file_path TEXT NOT NULL, status TEXT NOT NULL, uploaded_at TEXT NOT NULL)"
            )
            connection.execute(
                "INSERT INTO recordings VALUES ('old', 'birds.wav', 'birds.wav', 'done', '2026-10-20')"
            )

    migrate_database(db_path)
    migrate_database(db_path)

    recording = get_recording(db_path, "old")
    assert recording["status"] == "done"
    assert recording["current_analysis_attempt_id"] is None
    assert recording["analysis_queued_at"] is None

