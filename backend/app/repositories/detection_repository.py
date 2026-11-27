# Speichert, ersetzt und liest die einzelnen BirdNET-Erkennungen zu einer Aufnahme.


import sqlite3
from pathlib import Path
from uuid import uuid4
from contextlib import closing


# Eine Erkennung beschreibt einen Modelltreffer in einem Zeitabschnitt der WAV.
# Über recording_id lassen sich alle Treffer derselben Aufnahme wiederfinden.
def create_detection(
    db_path: Path,
    recording_id: str,
    species_name: str,
    start_seconds: float,
    end_seconds: float,
    confidence: float,
) -> str:
    """Speichert eine BirdNET-Erkennung in SQLite."""

    # Eindeutige ID für die Erkennung erzeugen
    detection_id = str(uuid4())

    with sqlite3.connect(db_path) as connection:
        # Fremdschlüsselprüfung aktivieren
        connection.execute("PRAGMA foreign_keys = ON")

        # Erkennung speichern
        connection.execute(
            """
            INSERT INTO detections (
                id,
                recording_id,
                species_name,
                start_seconds,
                end_seconds,
                confidence
            )
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                detection_id,
                recording_id,
                species_name,
                start_seconds,
                end_seconds,
                confidence,
            ),
        )

    return detection_id



def list_detections(
    db_path: Path,
    recording_id: str,
) -> list[dict]:
    """Gibt alle Erkennungen einer Aufnahme zurück."""

    with closing(sqlite3.connect(db_path)) as connection:
        cursor = connection.execute(
            """
            SELECT
                species_name,
                start_seconds,
                end_seconds,
                confidence
            FROM detections
            WHERE recording_id = ?
            ORDER BY start_seconds, end_seconds, id
            """,
            (recording_id,),
        )

        rows = cursor.fetchall()

    return [
        {
            "species_name": species_name,
            "start_seconds": start_seconds,
            "end_seconds": end_seconds,
            "confidence": confidence,
        }
        for (
            species_name,
            start_seconds,
            end_seconds,
            confidence,
        ) in rows
    ]


def create_detections(
    db_path: Path,
    recording_id: str,
    detections: list[dict],
) -> int:
    """Speichert mehrere Erkennungen atomar in SQLite."""

    with closing(sqlite3.connect(db_path)) as connection:
        # Fremdschlüsselprüfung aktivieren
        connection.execute("PRAGMA foreign_keys = ON")

        # Alle Inserts innerhalb einer Transaktion
        with connection:
            for detection in detections:
                connection.execute(
                    """
                    INSERT INTO detections (
                        id,
                        recording_id,
                        species_name,
                        start_seconds,
                        end_seconds,
                        confidence
                    )
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (
                        str(uuid4()),
                        recording_id,
                        detection["species_name"],
                        detection["start_seconds"],
                        detection["end_seconds"],
                        detection["confidence"],
                    ),
                )

    return len(detections)



# Hier wird nur die Trefferliste ersetzt. Beim Abschluss eines Worker-Auftrags
# schreibt complete_recording_analysis zusätzlich Status und Modellangaben in derselben Transaktion.
def replace_detections(
    db_path: Path,
    recording_id: str,
    detections: list[dict],
) -> int:
    """Ersetzt alle Erkennungen einer Aufnahme atomar."""

    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute("PRAGMA foreign_keys = ON")

        with connection:
            # 1. Bisherige Erkennungen entfernen
            connection.execute(
                """
                DELETE FROM detections
                WHERE recording_id = ?
                """,
                (recording_id,),
            )

            # 2. Neue Erkennungen speichern
            for detection in detections:
                connection.execute(
                    """
                    INSERT INTO detections (
                        id,
                        recording_id,
                        species_name,
                        start_seconds,
                        end_seconds,
                        confidence
                    )
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (
                        str(uuid4()),
                        recording_id,
                        detection["species_name"],
                        detection["start_seconds"],
                        detection["end_seconds"],
                        detection["confidence"],
                    ),
                )

    return len(detections)
