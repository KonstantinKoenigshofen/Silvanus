
import sqlite3

from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from typing import Literal


def initialize_database(db_path: Path) -> None:
    """Erstellt die Datenbanktabelle, falls sie nicht existiert."""

    db_path.parent.mkdir(parents=True, exist_ok=True)

    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute("""
            CREATE TABLE IF NOT EXISTS recordings (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                file_path TEXT NOT NULL,
                status TEXT NOT NULL,
                uploaded_at TEXT NOT NULL
            )
        """)

        # Prüfen, welche Spalten bereits existieren
        columns = {
            row[1]
            for row in connection.execute(
                "PRAGMA table_info(recordings)"
            )
        }

        # Bestehende Datenbanken bei Bedarf erweitern
        if "last_successful_analysis_at" not in columns:
            connection.execute(
                """
                ALTER TABLE recordings
                ADD COLUMN last_successful_analysis_at TEXT
                """
            )


        # Kennung des zuletzt abgeschlossenen
        # Analyseversuchs ergänzen.
        if "last_completed_analysis_attempt_id" not in columns:
            connection.execute(
                """
                ALTER TABLE recordings
                ADD COLUMN last_completed_analysis_attempt_id TEXT
                """
            )
    
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS detections (
                id TEXT PRIMARY KEY,
                recording_id TEXT NOT NULL,
                species_name TEXT NOT NULL,
                start_seconds REAL NOT NULL,
                end_seconds REAL NOT NULL,
                confidence REAL NOT NULL,

                FOREIGN KEY (recording_id)
                    REFERENCES recordings(id)
            )
            """
        )

        connection.commit()


def create_recording(
    db_path: Path,
    recording_id: str,
    filename: str,
    file_path: Path,
) -> None:
    """Speichert die Metadaten einer Aufnahme."""

    initialize_database(db_path)

    uploaded_at = datetime.now(timezone.utc).isoformat()

    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute(
            """
            INSERT INTO recordings
            (id, filename, file_path, status, uploaded_at)
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                filename,
                str(file_path),
                "uploaded",
                uploaded_at,
            ),
        )
        connection.commit()


def get_recording(
    db_path: Path,
    recording_id: str,
) -> dict | None:
    """Lädt eine Aufnahme anhand ihrer ID."""

    initialize_database(db_path)

    with closing(sqlite3.connect(db_path)) as connection:
        connection.row_factory = sqlite3.Row

        cursor = connection.execute(
            "SELECT * FROM recordings WHERE id = ?",
            (recording_id,),
        )

        row = cursor.fetchone()

        return dict(row) if row is not None else None

    
def list_recordings(db_path: Path) -> list[dict]:
    """Lädt alle Aufnahmen aus der Datenbank."""

    initialize_database(db_path)

    with closing(sqlite3.connect(db_path)) as connection:
        connection.row_factory = sqlite3.Row

        cursor = connection.execute(
            """
            SELECT
                id,
                filename,
                status,
                uploaded_at,
                last_completed_analysis_attempt_id
            FROM recordings
            ORDER BY uploaded_at DESC
            """
        )

        rows = cursor.fetchall()

        return [dict(row) for row in rows]



def claim_recording_for_analysis(
    db_path: Path,
    recording_id: str,
) -> bool:
    """Übernimmt eine Aufnahme atomar zur Analyse."""

    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            cursor = connection.execute(
                """
                UPDATE recordings
                SET status = 'processing'
                WHERE id = ?
                  AND status = 'uploaded'
                """,
                (recording_id,),
            )

            claimed = cursor.rowcount == 1

    return claimed



def finish_recording_analysis(
    db_path: Path,
    recording_id: str,
    final_status: Literal["done", "failed"],
    analysis_attempt_id: str | None = None,
) -> bool:
    """Schließt eine laufende Analyse atomar ab."""

    # Nur erlaubte Abschlusszustände akzeptieren
    if final_status not in ("done", "failed"):
        raise ValueError(
            f"Ungültiger Abschlussstatus: {final_status}"
        )

    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            cursor = connection.execute(
                """
                UPDATE recordings
                SET
                    status = ?,
                    last_completed_analysis_attempt_id =
                        COALESCE(
                            ?,
                            last_completed_analysis_attempt_id
                        )
                WHERE id = ?
                  AND status = 'processing'
                """,
                (
                    final_status,
                    analysis_attempt_id,
                    recording_id,
                ),
            )

            finished = cursor.rowcount == 1

    return finished




def claim_recording_for_reanalysis(
    db_path: Path,
    recording_id: str,
) -> bool:
    """Übernimmt eine Aufnahme für eine erneute Analyse."""

    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            cursor = connection.execute(
                """
                UPDATE recordings
                SET status = 'processing'
                WHERE id = ?
                  AND status IN ('done', 'failed')
                """,
                (recording_id,),
            )

            claimed = cursor.rowcount == 1

    return claimed



def get_recording_analysis_metadata(
    db_path: Path,
    recording_id: str,
) -> dict | None:
    """Liest den Analysezustand einer Aufnahme."""

    with closing(sqlite3.connect(db_path)) as connection:
        row = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    if row is None:
        return None

    return {
        "status": row[0],
        "last_successful_analysis_at": row[1],
    }
