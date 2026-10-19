
import pytest
import sqlite3
from datetime import datetime

from app.repositories.recording_repository import (
    initialize_database,
)
from app.repositories.detection_repository import (
    create_detection,
    list_detections,
)
from app.repositories.analysis_repository import (
    complete_recording_analysis,
)


def test_complete_analysis_updates_results_status_and_timestamp(
    tmp_path,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    old_timestamp = "2026-10-18T12:00:00+00:00"

    # Aufnahme mit laufender Reanalyse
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
                "processing",
                "2026-10-18T10:00:00+00:00",
                old_timestamp,
            ),
        )

    # Ergebnis der vorherigen Analyse
    old_detection = {
        "species_name": "Buteo buteo_Common Buzzard",
        "start_seconds": 0.0,
        "end_seconds": 3.0,
        "confidence": 0.93,
    }

    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        **old_detection,
    )

    # Neue Ergebnisse der Reanalyse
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

    # Act
    saved_count = complete_recording_analysis(
        db_path=db_path,
        recording_id=recording_id,
        detections=new_detections,
    )

    # Assert 1: Zwei neue Erkennungen gespeichert
    assert saved_count == 2

    # Assert 2: Alte Ergebnisse wurden ersetzt
    assert list_detections(
        db_path,
        recording_id,
    ) == new_detections

    # Assert 3: Status und Erfolgszeitpunkt aktualisiert
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "done"

    # Neuer Zeitstempel muss vorhanden und gültig sein
    assert timestamp is not None

    completed_at = datetime.fromisoformat(timestamp)

    assert completed_at.tzinfo is not None
    assert completed_at > datetime.fromisoformat(
        old_timestamp
    )



def test_complete_analysis_rolls_back_on_error(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"
    old_timestamp = "2026-10-18T12:00:00+00:00"

    # Aufnahme mit laufender Reanalyse anlegen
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
                "processing",
                "2026-10-18T10:00:00+00:00",
                old_timestamp,
            ),
        )

    # Erkennung aus einer früheren erfolgreichen Analyse
    old_detection = {
        "species_name": "Buteo buteo_Common Buzzard",
        "start_seconds": 0.0,
        "end_seconds": 3.0,
        "confidence": 0.93,
    }

    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        **old_detection,
    )

    # Neue Ergebnisse: Zweiter Eintrag ist ungültig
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

    # Act: Speicherung muss fehlschlagen
    with pytest.raises(sqlite3.IntegrityError):
        complete_recording_analysis(
            db_path=db_path,
            recording_id=recording_id,
            detections=new_detections,
        )

    # Assert 1: Alte Erkennung bleibt vorhanden
    saved_detections = list_detections(
        db_path,
        recording_id,
    )

    assert saved_detections == [old_detection]

    # Assert 2: Status und Erfolgszeitpunkt bleiben erhalten
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "processing"
    assert timestamp == old_timestamp



def test_complete_analysis_with_no_detections(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"
    old_timestamp = "2026-10-18T12:00:00+00:00"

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
                "processing",
                "2026-10-18T10:00:00+00:00",
                old_timestamp,
            ),
        )

    # Ergebnis einer früheren Analyse
    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    # Act: Reanalyse erkennt keine Vogelarten
    saved_count = complete_recording_analysis(
        db_path=db_path,
        recording_id=recording_id,
        detections=[],
    )

    # Assert: Analyse war erfolgreich
    assert saved_count == 0

    # Alte Ergebnisse wurden korrekt ersetzt
    assert list_detections(db_path, recording_id) == []

    # Status und Zeitstempel überprüfen
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "done"
    assert timestamp is not None

    completed_at = datetime.fromisoformat(timestamp)
    assert completed_at.tzinfo is not None
    assert completed_at > datetime.fromisoformat(
        old_timestamp
    )



@pytest.mark.parametrize(
    "initial_status",
    ["uploaded", "done", "failed"],
)
def test_complete_analysis_rejects_invalid_status(
    tmp_path,
    initial_status,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    initialize_database(db_path)

    recording_id = "recording-123"

    old_timestamp = (
        None
        if initial_status == "uploaded"
        else "2026-10-18T12:00:00+00:00"
    )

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
                initial_status,
                "2026-10-18T10:00:00+00:00",
                old_timestamp,
            ),
        )

    # Frühere Erkennung nur bei bereits
    # analysierten Aufnahmen anlegen
    old_detections = []

    if initial_status != "uploaded":
        old_detection = {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        }

        create_detection(
            db_path=db_path,
            recording_id=recording_id,
            **old_detection,
        )

        old_detections = [old_detection]

    new_detections = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        }
    ]

    # Act: Abschluss muss abgelehnt werden
    with pytest.raises(
        ValueError,
        match="nicht im Status processing",
    ):
        complete_recording_analysis(
            db_path=db_path,
            recording_id=recording_id,
            detections=new_detections,
        )

    # Assert: Bisherige Erkennungen bleiben erhalten
    assert list_detections(
        db_path, recording_id
    ) == old_detections

    # Status und Zeitpunkt bleiben unverändert
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == initial_status
    assert timestamp == old_timestamp
