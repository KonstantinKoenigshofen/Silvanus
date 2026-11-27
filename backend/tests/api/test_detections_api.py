# Prüft den HTTP-Abruf aktueller, früherer und noch nicht vorhandener Analysestände.


import json
import sqlite3
from contextlib import closing
from pathlib import Path

import pytest
from fastapi.exceptions import ResponseValidationError
from fastapi.testclient import TestClient

from app import config, main
from app.repositories.schema_migrations import migrate_database
from app.repositories.detection_repository import (
    create_detection,
)
from tests.analysis_examples import TEST_PROVENANCE


def _contract_example(name: str) -> dict:
    path = Path(__file__).resolve().parents[3] / "fixtures" / "analysis_results.json"
    return json.loads(path.read_text(encoding="utf-8"))[name]


def _seed_unversioned_results(species_name: str, confidence: float = 0.84) -> list[tuple]:
    rows = [
        ("detection-1", "legacy", "Erithacus rubecula_European Robin", 0.0, 3.0, 0.91),
        ("detection-2", "legacy", species_name, 3.0, 6.0, confidence),
    ]
    with closing(sqlite3.connect(config.DB_PATH)) as db, db:
        assert db.execute("PRAGMA user_version").fetchone() == (0,)
        db.execute("""
            CREATE TABLE recordings (
                id TEXT PRIMARY KEY, filename TEXT NOT NULL, file_path TEXT NOT NULL,
                status TEXT NOT NULL, uploaded_at TEXT NOT NULL, last_successful_analysis_at TEXT
            )
            """)
        db.execute(
            "INSERT INTO recordings VALUES (?, ?, ?, ?, ?, ?)",
            ("legacy", "forest.wav", "legacy.wav", "done",
             "2026-10-20T10:00:00Z", "2026-10-20T12:00:00Z"),
        )
        db.execute("""
            CREATE TABLE detections (
                id TEXT PRIMARY KEY, recording_id TEXT NOT NULL, species_name TEXT NOT NULL,
                start_seconds REAL NOT NULL, end_seconds REAL NOT NULL, confidence REAL NOT NULL,
                FOREIGN KEY (recording_id) REFERENCES recordings(id)
            )
            """)
        db.executemany("INSERT INTO detections VALUES (?, ?, ?, ?, ?, ?)", rows)
    return rows


@pytest.mark.parametrize("species_name", ["", " \t\n ", " \t\ufeff "])
def test_get_detections_reports_blank_species_in_migrated_recording(species_name):
    stored = _seed_unversioned_results(species_name)

    with TestClient(main.app) as client:
        response = client.get("/recordings/legacy/detections")

    assert response.status_code == 409
    assert response.json() == {
        "detail": {
            "code": "invalid_stored_detection",
            "recording_id": "legacy",
            "message": (
                "In den gespeicherten Analyseergebnissen fehlt bei "
                "mindestens einem Treffer der Artname."
            ),
        },
    }
    with closing(sqlite3.connect(config.DB_PATH)) as db:
        assert db.execute("PRAGMA user_version").fetchone() == (1,)
        assert db.execute("SELECT * FROM detections ORDER BY id").fetchall() == stored


def test_get_detections_preserves_other_response_validation_errors():
    _seed_unversioned_results("Parus major_Great Tit", confidence=1.5)

    with TestClient(main.app) as client:
        with pytest.raises(ResponseValidationError) as error:
            client.get("/recordings/legacy/detections")

    assert error.value.errors()[0]["loc"] == ("response", "detections", 1, "confidence")


# Beim Lesen der Antworten auf results_state achten. Dieselbe leere Trefferliste
# kann zu einer ausstehenden Analyse oder einem erfolgreichen Lauf gehören.
def test_get_detections_returns_successful_analysis_results(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte SQLite-Datenbank
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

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

    assert response.json() == _contract_example("with_detection")



# Prüft, dass ein fehlgeschlagener Folgeversuch die früheren Ergebnisse weiter abrufbar lässt.
def test_get_detections_returns_previous_results_after_failed_reanalysis(
    tmp_path,
    monkeypatch,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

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


# Prüft HTTP 404 beim Abfragen von Treffern einer unbekannten Aufnahme.
def test_get_detections_returns_404_for_missing_recording(
    tmp_path,
    monkeypatch,
):
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    client = TestClient(main.app)

    response = client.get(
        "/recordings/does-not-exist/detections"
    )

    assert response.status_code == 404
    assert response.json() == {
        "detail": "Aufnahme nicht gefunden",
    }

# Prüft, dass vor dem ersten erfolgreichen Lauf der Ergebniszustand none gemeldet wird.
def test_get_detections_returns_none_before_first_analysis(
    tmp_path,
    monkeypatch,
):
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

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

# Prüft, dass ein erfolgreicher Lauf ohne Treffer den Zustand current zurückgibt.
def test_get_detections_returns_current_with_empty_results(
    tmp_path,
    monkeypatch,
):
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"
    successful_at = "2026-10-20T12:00:00+00:00"

    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at,
                last_successful_analysis_at,
                analysis_provenance
            )
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "done",
                "2026-10-20T10:00:00+00:00",
                successful_at,
                json.dumps(TEST_PROVENANCE),
            ),
        )

    # Absichtlich keine Detections einfügen!

    client = TestClient(main.app)

    response = client.get(
        f"/recordings/{recording_id}/detections"
    )

    assert response.status_code == 200

    assert response.json() == _contract_example("without_detections")
