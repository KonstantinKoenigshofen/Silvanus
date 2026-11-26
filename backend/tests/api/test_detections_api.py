
import sqlite3

from fastapi.testclient import TestClient

from app import config, main
from app.repositories.recording_repository import (
    initialize_database,
)
from app.repositories.detection_repository import (
    create_detection,
)


# Beim Lesen der Antworten auf results_state achten. Dieselbe leere Trefferliste
# kann zu einer ausstehenden Analyse oder einem erfolgreichen Lauf gehören.
def test_get_detections_returns_successful_analysis_results(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte SQLite-Datenbank
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"
    successful_at = "2026-10-20T12:00:00+00:00"

    # Bereits erfolgreich analysierte Aufnahme
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id,
                filename,
                file_path,
                status,
                uploaded_at,
                last_successful_analysis_at
            )
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "done",
                "2026-10-20T10:00:00+00:00",
                successful_at,
            ),
        )

    # Eine gespeicherte BirdNET-Erkennung
    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Erithacus rubecula_European Robin",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.91,
    )

    client = TestClient(main.app)

    # Act: Erkennungen über HTTP abrufen
    response = client.get(
        f"/recordings/{recording_id}/detections"
    )

    # Assert: Erfolgreiche HTTP-Antwort
    assert response.status_code == 200

    assert response.json() == {
        "recording_id": recording_id,
        "status": "done",
        "analysis_provenance": None,
        "last_successful_analysis_at": successful_at,
        "results_state": "current",
        "detections": [
            {
                "species_name": (
                    "Erithacus rubecula_European Robin"
                ),
                "start_seconds": 0.0,
                "end_seconds": 3.0,
                "confidence": 0.91,
            }
        ],
    }



def test_get_detections_returns_previous_results_after_failed_reanalysis(
    tmp_path,
    monkeypatch,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"
    previous_success = "2026-10-19T12:00:00+00:00"

    # Die letzte Reanalyse ist fehlgeschlagen.
    # Eine frühere Analyse war erfolgreich.
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id,
                filename,
                file_path,
                status,
                uploaded_at,
                last_successful_analysis_at
            )
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "failed",
                "2026-10-19T10:00:00+00:00",
                previous_success,
            ),
        )

    # Erkennung aus der früheren erfolgreichen Analyse
    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    client = TestClient(main.app)

    # Act
    response = client.get(
        f"/recordings/{recording_id}/detections"
    )

    # Assert
    assert response.status_code == 200

    assert response.json() == {
        "recording_id": recording_id,
        "status": "failed",
        "analysis_provenance": None,
        "last_successful_analysis_at": previous_success,
        "results_state": "previous",
        "detections": [
            {
                "species_name": "Buteo buteo_Common Buzzard",
                "start_seconds": 0.0,
                "end_seconds": 3.0,
                "confidence": 0.93,
            }
        ],
    }


def test_get_detections_returns_404_for_missing_recording(
    tmp_path,
    monkeypatch,
):
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    client = TestClient(main.app)

    response = client.get(
        "/recordings/does-not-exist/detections"
    )

    assert response.status_code == 404
    assert response.json() == {
        "detail": "Aufnahme nicht gefunden",
    }

def test_get_detections_returns_none_before_first_analysis(
    tmp_path,
    monkeypatch,
):
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"

    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "uploaded",
                "2026-10-20T10:00:00+00:00",
            ),
        )

    client = TestClient(main.app)

    response = client.get(
        f"/recordings/{recording_id}/detections"
    )

    assert response.status_code == 200

    assert response.json() == {
        "recording_id": recording_id,
        "status": "uploaded",
        "analysis_provenance": None,
        "last_successful_analysis_at": None,
        "results_state": "none",
        "detections": [],
    }

def test_get_detections_returns_current_with_empty_results(
    tmp_path,
    monkeypatch,
):
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"
    successful_at = "2026-10-20T12:00:00+00:00"

    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at,
                last_successful_analysis_at
            )
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "done",
                "2026-10-20T10:00:00+00:00",
                successful_at,
            ),
        )

    # Absichtlich keine Detections einfügen!

    client = TestClient(main.app)

    response = client.get(
        f"/recordings/{recording_id}/detections"
    )

    assert response.status_code == 200

    assert response.json() == {
        "recording_id": recording_id,
        "status": "done",
        "analysis_provenance": None,
        "last_successful_analysis_at": successful_at,
        "results_state": "current",
        "detections": [],
    }