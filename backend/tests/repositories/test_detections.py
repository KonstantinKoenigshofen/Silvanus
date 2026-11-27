# Prüft das Speichern, Filtern und Ersetzen von Treffern in SQLite einschließlich
# Rollbacks.


import pytest
import sqlite3

from app.repositories.schema_migrations import migrate_database
from app.repositories.detection_repository import (
    create_detection,
    create_detections,
    list_detections,
    replace_detections,
)

# Prüft, dass beim Einrichten einer neuen Datenbank die Tabelle für Treffer entsteht.
def test_migrate_database_creates_detections_table(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"

    # Act
    migrate_database(db_path)

    # Assert: Die Tabelle hat die benötigten Spalten
    with sqlite3.connect(db_path) as connection:
        columns = {
            row[1]
            for row in connection.execute(
                "PRAGMA table_info(detections)"
            )
        }

        foreign_keys = {
            (row[2], row[3], row[4])
            for row in connection.execute(
                "PRAGMA foreign_key_list(detections)"
            )
        }

    assert columns >= {
        "id",
        "recording_id",
        "species_name",
        "start_seconds",
        "end_seconds",
        "confidence",
    }

    # Jede Erkennung gehört zu einer Aufnahme
    assert (
        "recordings",
        "recording_id",
        "id",
    ) in foreign_keys


# Prüft, ob eine einzelne Erkennung mit ihren Angaben in SQLite gespeichert wird.
def test_create_detection_saves_to_database(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Wir legen zuerst eine Aufnahme an,
    # zu der die Erkennung gehören soll.
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path, status, uploaded_at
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
    detection_id = create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    # Assert: Es wurde eine ID erzeugt.
    assert detection_id

    # Die Erkennung steht tatsächlich in SQLite.
    with sqlite3.connect(db_path) as connection:
        result = connection.execute(
            """
            SELECT
                recording_id,
                species_name,
                start_seconds,
                end_seconds,
                confidence
            FROM detections
            WHERE id = ?
            """,
            (detection_id,),
        ).fetchone()

    assert result == (
        recording_id,
        "Buteo buteo_Common Buzzard",
        0.0,
        3.0,
        0.93,
    )


# Prüft, dass zu einer unbekannten Aufnahme kein Treffer gespeichert werden kann.
def test_create_detection_rejects_unknown_recording(tmp_path):
    # Arrange: Leere Datenbank mit beiden Tabellen
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    # Act & Assert:
    # Die Aufnahme "unknown-recording" existiert nicht.
    with pytest.raises(
        sqlite3.IntegrityError,
        match="FOREIGN KEY constraint failed",
    ):
        create_detection(
            db_path=db_path,
            recording_id="unknown-recording",
            species_name="Buteo buteo_Common Buzzard",
            start_seconds=0.0,
            end_seconds=3.0,
            confidence=0.93,
        )

    # Es darf keine Erkennung gespeichert worden sein.
    with sqlite3.connect(db_path) as connection:
        count = connection.execute(
            "SELECT COUNT(*) FROM detections"
        ).fetchone()[0]

    assert count == 0


# Liest die zuvor gespeicherten Treffer wieder aus und vergleicht ihre Felder.
def test_list_detections_returns_saved_detections(tmp_path):
    # Arrange: Datenbank vorbereiten
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Eine Aufnahme anlegen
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

    # Eine Vogelerkennung speichern
    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    # Act: Erkennungen abrufen
    detections = list_detections(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Assert
    assert detections == [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        }
    ]



# Prüft Auswahl und Reihenfolge der Treffer sowie die leere Ergebnisliste.
@pytest.mark.parametrize(
    "recording_id, expected",
    [
        (
            "recording-a",
            [
                ("Buteo buteo_Common Buzzard", 0.0),
                ("Erithacus rubecula_European Robin", 6.0),
            ],
        ),
        (
            "recording-b",
            [
                ("Garrulus glandarius_Eurasian Jay", 3.0),
            ],
        ),
        (
            "recording-empty",
            [],
        ),
    ],
)
def test_list_detections_filters_sorts_and_handles_empty(
    tmp_path,
    recording_id,
    expected,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    # Drei Aufnahmen anlegen
    with sqlite3.connect(db_path) as connection:
        connection.executemany(
            """
            INSERT INTO recordings (
                id, filename, file_path, status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            [
                (
                    rec_id,
                    f"{rec_id}.wav",
                    f"data/recordings/{rec_id}.wav",
                    "uploaded",
                    "2026-10-19T12:00:00+00:00",
                )
                for rec_id in (
                    "recording-a",
                    "recording-b",
                    "recording-empty",
                )
            ],
        )

    # Aufnahme A: Spätere Erkennung ZUERST speichern
    create_detection(
        db_path=db_path,
        recording_id="recording-a",
        species_name="Erithacus rubecula_European Robin",
        start_seconds=6.0,
        end_seconds=9.0,
        confidence=0.78,
    )

    # Aufnahme B: Eine andere Vogelart
    create_detection(
        db_path=db_path,
        recording_id="recording-b",
        species_name="Garrulus glandarius_Eurasian Jay",
        start_seconds=3.0,
        end_seconds=6.0,
        confidence=0.85,
    )

    # Aufnahme A: Frühere Erkennung ZULETZT speichern
    create_detection(
        db_path=db_path,
        recording_id="recording-a",
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    # Act
    detections = list_detections(
        db_path=db_path,
        recording_id=recording_id,
    )

    # Assert
    actual = [
        (
            detection["species_name"],
            detection["start_seconds"],
        )
        for detection in detections
    ]

    assert actual == expected



# Prüft das gemeinsame Speichern mehrerer Erkennungen einer Aufnahme.
def test_create_detections_saves_multiple_results(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Zugehörige Aufnahme erstellen
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path, status, uploaded_at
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

    # Zwei BirdNET-Erkennungen
    detections = [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        },
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        },
    ]

    # Act
    saved_count = create_detections(
        db_path=db_path,
        recording_id=recording_id,
        detections=detections,
    )

    # Assert
    assert saved_count == 2

    saved_detections = list_detections(
        db_path=db_path,
        recording_id=recording_id,
    )

    assert saved_detections == detections



# Ein Fehler mitten in mehreren INSERTs darf keinen halben Ergebnissatz
# hinterlassen. Deshalb wird nach dem Fehler nochmal aus der Datenbank gelesen.
def test_create_detections_rolls_back_on_error(tmp_path):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Existierende Aufnahme anlegen
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path, status, uploaded_at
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

    detections = [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        },
        {
            # Ungültig: species_name darf nicht NULL sein
            "species_name": None,
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        },
    ]

    # Act: Die zweite Erkennung muss einen Fehler auslösen
    with pytest.raises(sqlite3.IntegrityError):
        create_detections(
            db_path=db_path,
            recording_id=recording_id,
            detections=detections,
        )

    # Assert: Auch die erste Erkennung wurde zurückgerollt
    saved_detections = list_detections(
        db_path=db_path,
        recording_id=recording_id,
    )

    assert saved_detections == []



# Prüft, dass beim gescheiterten Ersetzen die alte Trefferliste wiederhergestellt wird.
def test_replace_detections_rolls_back_on_error(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Existierende Aufnahme anlegen
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path, status, uploaded_at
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

    # Bisheriges Ergebnis speichern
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

    # Neue Ergebnisse: Das zweite ist ungültig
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

    # Act: Ersetzen muss fehlschlagen
    with pytest.raises(sqlite3.IntegrityError):
        replace_detections(
            db_path=db_path,
            recording_id=recording_id,
            detections=new_detections,
        )

    # Assert: Ursprüngliche Erkennung bleibt erhalten
    saved_detections = list_detections(
        db_path=db_path,
        recording_id=recording_id,
    )

    assert saved_detections == [old_detection]
