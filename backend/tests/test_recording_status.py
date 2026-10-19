
import sqlite3
import pytest

from app.repositories.recording_repository import (
    initialize_database,
    get_recording,
    claim_recording_for_analysis,
    finish_recording_analysis,
    claim_recording_for_reanalysis,
)


def insert_recording_with_status(
    db_path,
    recording_id,
    status,
):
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
                status,
                "2026-10-19T12:00:00+00:00",
            ),
        )



def test_claim_recording_changes_status_to_processing(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    # Eine hochgeladene Aufnahme anlegen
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
                "2026-10-19T12:00:00+00:00",
            ),
        )

    # Ausgangszustand prüfen
    recording = get_recording(db_path, recording_id)
    assert recording["status"] == "uploaded"

    # Act: Analyseauftrag übernehmen
    claimed = claim_recording_for_analysis(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Assert: Auftrag wurde übernommen
    assert claimed is True

    # Der Status wurde dauerhaft gespeichert
    updated_recording = get_recording(
        db_path,
        recording_id,
    )

    assert updated_recording["status"] == "processing"



def test_recording_cannot_be_claimed_twice(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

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
                "2026-10-19T12:00:00+00:00",
            ),
        )

    # Act
    first_claim = claim_recording_for_analysis(
        db_path, recording_id
    )

    second_claim = claim_recording_for_analysis(
        db_path, recording_id
    )

    # Assert
    assert first_claim is True
    assert second_claim is False

    recording = get_recording(db_path, recording_id)
    assert recording["status"] == "processing"



def test_claim_unknown_recording_returns_false(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    # Act
    claimed = claim_recording_for_analysis(
        db_path,
        "unknown-recording",
    )

    # Assert
    assert claimed is False



@pytest.mark.parametrize(
    "final_status",
    ["done", "failed"],
)
def test_finish_recording_analysis(
    tmp_path,
    final_status,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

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
                "2026-10-19T12:00:00+00:00",
            ),
        )

    # Aufnahme zuerst zur Analyse übernehmen
    claimed = claim_recording_for_analysis(
        db_path,
        recording_id,
    )

    assert claimed is True

    # Act: Analyse abschließen
    finished = finish_recording_analysis(
        db_path=db_path,
        recording_id=recording_id,
        final_status=final_status,
    )

    # Assert
    assert finished is True

    recording = get_recording(
        db_path,
        recording_id,
    )

    assert recording["status"] == final_status



@pytest.mark.parametrize(
    "initial_status, final_status",
    [
        ("uploaded", "done"),
        ("uploaded", "failed"),
        ("done", "failed"),
        ("failed", "done"),
    ],
)
def test_finish_rejects_invalid_status_transitions(
    tmp_path,
    initial_status,
    final_status,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    insert_recording_with_status(
        db_path,
        recording_id,
        initial_status,
    )

    # Act
    finished = finish_recording_analysis(
        db_path=db_path,
        recording_id=recording_id,
        final_status=final_status,
    )

    # Assert: Übergang wurde abgelehnt
    assert finished is False

    # Der ursprüngliche Status muss erhalten bleiben
    recording = get_recording(db_path, recording_id)

    assert recording["status"] == initial_status



def test_finish_rejects_invalid_final_status(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    insert_recording_with_status(
        db_path,
        recording_id,
        "processing",
    )

    with pytest.raises(
        ValueError,
        match="Ungültiger Abschlussstatus",
    ):
        finish_recording_analysis(
            db_path,
            recording_id,
            "uploaded",
        )

    recording = get_recording(db_path, recording_id)

    assert recording["status"] == "processing"




def test_finish_unknown_recording_returns_false(tmp_path):
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    finished = finish_recording_analysis(
        db_path,
        "unknown-recording",
        "done",
    )

    assert finished is False



@pytest.mark.parametrize(
    "initial_status",
    ["done", "failed"],
)
def test_claim_recording_for_reanalysis(
    tmp_path,
    initial_status,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    insert_recording_with_status(
        db_path=db_path,
        recording_id=recording_id,
        status=initial_status,
    )

    # Act
    claimed = claim_recording_for_reanalysis(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Assert
    assert claimed is True

    recording = get_recording(db_path, recording_id)

    assert recording["status"] == "processing"



@pytest.mark.parametrize(
    "initial_status",
    ["uploaded", "processing"],
)
def test_reanalysis_rejects_invalid_initial_status(
    tmp_path,
    initial_status,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    insert_recording_with_status(
        db_path=db_path,
        recording_id=recording_id,
        status=initial_status,
    )

    # Act
    claimed = claim_recording_for_reanalysis(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Assert: Reanalyse wurde abgelehnt
    assert claimed is False

    # Der Status darf sich nicht verändert haben
    recording = get_recording(db_path, recording_id)

    assert recording["status"] == initial_status


    
def test_reanalysis_cannot_be_claimed_twice(tmp_path):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    # Bereits erfolgreich analysierte Aufnahme
    insert_recording_with_status(
        db_path=db_path,
        recording_id=recording_id,
        status="done",
    )

    # Act: Erste Reanalyse-Übernahme
    first_claim = claim_recording_for_reanalysis(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Act: Zweiter Übernahmeversuch
    second_claim = claim_recording_for_reanalysis(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Assert
    assert first_claim is True
    assert second_claim is False

    # Der Status bleibt auf processing
    recording = get_recording(db_path, recording_id)

    assert recording["status"] == "processing"


def test_recordings_have_last_successful_analysis_at(tmp_path):
    db_path = tmp_path / "silvanus-test.db"

    initialize_database(db_path)

    with sqlite3.connect(db_path) as connection:
        columns = {
            row[1]
            for row in connection.execute(
                "PRAGMA table_info(recordings)"
            )
        }

    assert "last_successful_analysis_at" in columns


def test_existing_recordings_are_migrated(tmp_path):
    db_path = tmp_path / "silvanus-test.db"

    # Arrange: Alte Datenbankstruktur simulieren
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
                id, filename, file_path,
                status, uploaded_at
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

    # Act: Unsere Initialisierung soll das Schema erweitern
    initialize_database(db_path)

    # Assert: Alte Daten bleiben erhalten
    with sqlite3.connect(db_path) as connection:
        result = connection.execute(
            """
            SELECT filename, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            ("recording-123",),
        ).fetchone()

    assert result == ("birds.wav", None)
