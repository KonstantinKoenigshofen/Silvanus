# Prüft, wann ein Analyseversuch wiederholt werden darf und welche Ergebnisse erhalten
# bleiben.

import sqlite3
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.repositories.analysis_job_repository import request_recording_analysis
from app.repositories.detection_repository import create_detection, list_detections
from app.repositories.recording_repository import create_recording, get_recording
from app.services.recordings import analysis_request_service


# Der gespeicherte Status entscheidet auch bei einem direkten API-Aufruf, ob
# ein neuer Versuch erlaubt ist. Die Knöpfe in Flutter sind nur die erste Prüfung.
# Legt eine Aufnahme mit früheren Treffern im gewünschten Status an und liest ihren
# Ausgangszustand.
def saved_recording(status):
    create_recording(config.DB_PATH, "one", "one.wav", config.UPLOAD_DIR / "one.wav")
    with sqlite3.connect(config.DB_PATH) as connection:
        connection.execute(
            "UPDATE recordings SET status=?, last_successful_analysis_at=?, "
            "last_completed_analysis_attempt_id=? WHERE id='one'",
            (status, "2026-10-01T12:00:00+00:00", "previous"),
        )
    create_detection(config.DB_PATH, "one", "Robin", 0, 3, 0.9)
    return get_recording(config.DB_PATH, "one"), list_detections(config.DB_PATH, "one")


# Prüft an den möglichen Einstiegspunkten, dass ein erfolgreicher Abschluss erhalten bleibt.
@pytest.mark.parametrize("reanalyze", [False, True])
@pytest.mark.parametrize("entry_point", ["api", "repository", "stale_service_read"])
def test_successful_analysis_cannot_be_replaced(prepared_database, monkeypatch, reanalyze, entry_point):
    before, detections = saved_recording("done")
    queue = Mock()
    queue.submit.return_value = True
    monkeypatch.setattr(main.app.state, "analysis_queue", queue, raising=False)

    if entry_point == "repository":
        assert request_recording_analysis(
            config.DB_PATH, "one", "new", reanalyze=reanalyze
        ) is None
    else:
        if entry_point == "stale_service_read":
            # Der Vorababruf sieht noch einen zulässigen Stand; maßgeblich ist
            # die atomare Entscheidung auf dem inzwischen erfolgreichen Datensatz.
            monkeypatch.setattr(analysis_request_service, "get_recording", lambda *_: {
                **before, "status": "failed" if reanalyze else "uploaded"
            })
        response = TestClient(main.app).post(
            "/recordings/one/analyze", json={"reanalyze": reanalyze}
        )
        assert response.status_code == 409

    queue.submit.assert_not_called()
    assert get_recording(config.DB_PATH, "one") == before
    assert list_detections(config.DB_PATH, "one") == detections


# Prüft, dass ein neuer Versuch nach einem Fehler die früheren Treffer beim Einreihen bewahrt.
def test_failed_analysis_remains_retryable_without_changing_previous_results(prepared_database, monkeypatch):
    before, detections = saved_recording("failed")
    queue = Mock()
    queue.submit.return_value = True
    monkeypatch.setattr(main.app.state, "analysis_queue", queue, raising=False)
    client = TestClient(main.app)

    response = client.post("/recordings/one/analyze", json={"reanalyze": True})

    assert response.status_code == 202
    queued = get_recording(config.DB_PATH, "one")
    assert queued["status"] == "queued"
    assert queued["current_analysis_attempt_id"] == response.json()["analysis_attempt_id"]
    assert queued["last_successful_analysis_at"] == before["last_successful_analysis_at"]
    assert list_detections(config.DB_PATH, "one") == detections
    assert client.post("/recordings/one/analyze", json={"reanalyze": True}).status_code == 409
    queue.submit.assert_called_once_with("one", analysis_attempt_id=queued["current_analysis_attempt_id"])
