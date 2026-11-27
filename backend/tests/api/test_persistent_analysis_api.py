# Prüft gespeicherte Aufträge an der HTTP-Grenze und ihre Wiederaufnahme beim
# Backendstart.

import io
import sqlite3
import wave
from pathlib import Path
from unittest.mock import Mock, call

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.repositories.recording_repository import create_recording, get_recording


# Stellt den API-Tests eine kontrollierbare Queue für die Versuchsübergabe bereit.
@pytest.fixture
def queue(prepared_database, monkeypatch):
    result = Mock()
    result.submit.return_value = True
    monkeypatch.setattr(main.app.state, "analysis_queue", result, raising=False)
    monkeypatch.setattr(main, "create_analysis_queue", lambda: result)
    return result


# Legt eine Testaufnahme mit vorgegebenem Ausgangsstatus an.
def add_recording(recording_id, status="uploaded"):
    create_recording(config.DB_PATH, recording_id, recording_id + ".wav", Path(recording_id + ".wav"))
    with sqlite3.connect(config.DB_PATH) as connection:
        connection.execute("UPDATE recordings SET status=? WHERE id=?", (status, recording_id))


# So lässt sich ein Neustart nachstellen. Die alte RAM-Queue fehlt, ihre
# wartenden Aufträge und deren ursprüngliche IDs stehen noch in SQLite.
# Legt die gespeicherten Analyseaufträge für die anschließende Neustartprüfung an.
def seed_persisted_jobs():
    # This database snapshot represents durable jobs left by an earlier process.
    for recording_id, attempt, timestamp in [
        ("later", "attempt-later", "2026-10-23T10:01:00+00:00"),
        ("earlier", "attempt-earlier", "2026-10-23T10:00:00+00:00"),
    ]:
        add_recording(recording_id, "queued")
        with sqlite3.connect(config.DB_PATH) as connection:
            connection.execute(
                "UPDATE recordings SET current_analysis_attempt_id=?, analysis_queued_at=? WHERE id=?",
                (attempt, timestamp, recording_id),
            )


# Prüft beim Upload, dass der Auftrag bereits vor der Meldung an die Queue gespeichert ist.
def test_upload_saves_attempt_before_notifying_queue(queue):
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(16000)
        audio.writeframes(b"\x00\x00" * 160)

    # Liest während der Übergabe an die Testqueue den bereits gespeicherten Auftragsstand.
    def accept(recording_id, **kwargs):
        row = get_recording(config.DB_PATH, recording_id)
        assert row["status"] == "queued"
        assert row["current_analysis_attempt_id"] == kwargs["analysis_attempt_id"]
        assert row["analysis_queued_at"] is not None
        assert (config.UPLOAD_DIR / row["file_path"]).read_bytes() == buffer.getvalue()
        return True

    queue.submit.side_effect = accept
    response = TestClient(main.app).post(
        "/recordings", files={"file": ("birds.wav", buffer.getvalue(), "audio/wav")}
    )
    assert response.status_code == 201
    assert response.json()["status"] == "uploaded"
    assert response.json()["analysis_status"] == "queued"
    queue.submit.assert_called_once_with(
        response.json()["id"], analysis_attempt_id=response.json()["analysis_attempt_id"]
    )


# Prüft, dass schon der Datenbankstatus eine zweite Anforderung für dieselbe Aufnahme sperrt.
def test_second_request_is_rejected_without_relying_on_ram_queue(queue):
    add_recording("one")
    client = TestClient(main.app)
    first = client.post("/recordings/one/analyze", json={"reanalyze": False})
    second = client.post("/recordings/one/analyze", json={"reanalyze": False})
    assert first.status_code == 202
    assert second.status_code == 409
    queue.submit.assert_called_once()
    listed = client.get("/recordings").json()[0]
    assert listed["status"] == "queued"
    assert listed["current_analysis_attempt_id"] == first.json()["analysis_attempt_id"]
    single = client.get("/recordings/one").json()
    assert single["current_analysis_attempt_id"] == first.json()["analysis_attempt_id"]


# Prüft die Rückkehr zum Vorstatus, wenn die Queue den vorbereiteten Auftrag nicht annimmt.
@pytest.mark.parametrize("previous", ["uploaded", "failed"])
def test_failed_ram_submission_restores_previous_state(previous, queue):
    add_recording("one", previous)

    # Kontrolliert den Zwischenstatus und simuliert eine nicht mehr verfügbare Queue.
    def stopped(recording_id, **kwargs):
        assert get_recording(config.DB_PATH, recording_id)["status"] == "queued"
        raise RuntimeError("Queue stopped")

    queue.submit.side_effect = stopped
    response = TestClient(main.app).post(
        "/recordings/one/analyze", json={"reanalyze": previous != "uploaded"}
    )
    assert response.status_code == 503
    row = get_recording(config.DB_PATH, "one")
    assert row["status"] == previous
    assert row["current_analysis_attempt_id"] is None
    assert row["analysis_queued_at"] is None


# Prüft, wie der Neustart einen unterbrochenen älteren Versuch als fehlgeschlagen abschließt.
def test_startup_marks_legacy_processing_as_failed(queue):
    add_recording("interrupted", "processing")
    add_recording("untouched", "uploaded")
    with TestClient(main.app):
        row = get_recording(config.DB_PATH, "interrupted")
        assert row["status"] == "failed"
        assert row["current_analysis_attempt_id"] is None
        assert row["last_completed_analysis_attempt_id"] is None
        assert get_recording(config.DB_PATH, "untouched")["status"] == "uploaded"
    queue.submit.assert_not_called()


# Prüft Reihenfolge und ursprüngliche Kennungen der beim Start wieder eingereihten Aufträge.
def test_startup_replays_persisted_jobs_with_same_ids_in_original_order(queue):
    seed_persisted_jobs()
    with TestClient(main.app):
        assert queue.submit.call_args_list == [
            call("earlier", analysis_attempt_id="attempt-earlier"),
            call("later", analysis_attempt_id="attempt-later"),
        ]
    queue.start.assert_called_once()
    queue.stop.assert_called_once()
    assert main.app.state.analysis_queue is None


# Prüft, dass ein Fehler beim Wiedereinreihen den Start beendet und die Aufträge erhalten
# bleiben.
@pytest.mark.parametrize("failure", [False, RuntimeError("Queue unavailable")])
def test_failed_replay_aborts_start_and_keeps_durable_jobs(failure, queue):
    seed_persisted_jobs()
    if isinstance(failure, Exception):
        queue.submit.side_effect = failure
    else:
        queue.submit.return_value = failure
    with pytest.raises(RuntimeError):
        with TestClient(main.app):
            pytest.fail("Startup must not succeed without replay")
    queue.stop.assert_called_once()
    assert main.app.state.analysis_queue is None
    for recording_id in ["earlier", "later"]:
        assert get_recording(config.DB_PATH, recording_id)["status"] == "queued"
    # The instance lock must also be released after a startup failure.
    queue.submit.side_effect = None
    queue.submit.return_value = True
    with TestClient(main.app):
        pass


# Prüft, dass eine zweite Instanz keine Aufträge des laufenden Backends übernehmen kann.
def test_second_backend_instance_cannot_recover_jobs_of_live_instance(queue):
    with TestClient(main.app):
        with pytest.raises(RuntimeError):
            with TestClient(main.app):
                pytest.fail("A second instance must not run recovery")
        assert main.app.state.analysis_queue is queue
    queue.start.assert_called_once()
    queue.stop.assert_called_once()
