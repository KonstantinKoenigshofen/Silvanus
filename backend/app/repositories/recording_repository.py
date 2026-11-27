# Verwaltet Metadaten und Kontext der Aufnahmen.


import sqlite3

from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path


def create_recording(
    db_path: Path,
    recording_id: str,
    filename: str,
    file_path: Path,
    *,
    recorded_at: str | None = None,
    location: str | None = None,
) -> None:
    """Speichert die Metadaten einer Aufnahme."""

    uploaded_at = datetime.now(timezone.utc).isoformat()

    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute(
            """
            INSERT INTO recordings
            (id, filename, file_path, status, uploaded_at, recorded_at, location)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                filename,
                str(file_path),
                "uploaded",
                uploaded_at,
                recorded_at,
                location,
            ),
        )
        connection.commit()


def get_recording(
    db_path: Path,
    recording_id: str,
) -> dict | None:
    """Lädt eine Aufnahme anhand ihrer ID."""

    with closing(sqlite3.connect(db_path)) as connection:
        connection.row_factory = sqlite3.Row

        cursor = connection.execute(
            "SELECT * FROM recordings WHERE id = ?",
            (recording_id,),
        )

        row = cursor.fetchone()

        return dict(row) if row is not None else None


# Bei einer Teiländerung entscheidet pro Feld seine Anwesenheit in changes, ob SQLite es überschreibt.
def update_recording_context(db_path: Path, recording_id: str, changes: dict) -> bool:
    """Aktualisiert nur mitgesendete Beobachtungsdaten in einer Transaktion."""
    with closing(sqlite3.connect(db_path)) as connection:
        cursor = connection.execute(
            """
            UPDATE recordings
            SET recorded_at = CASE WHEN ? THEN ? ELSE recorded_at END,
                location = CASE WHEN ? THEN ? ELSE location END
            WHERE id = ?
            """,
            ("recorded_at" in changes, changes.get("recorded_at"),
             "location" in changes, changes.get("location"), recording_id),
        )
        connection.commit()
        return cursor.rowcount == 1

    
def list_recordings(db_path: Path) -> list[dict]:
    """Lädt alle Aufnahmen aus der Datenbank."""

    with closing(sqlite3.connect(db_path)) as connection:
        connection.row_factory = sqlite3.Row

        cursor = connection.execute(
            """
            SELECT
                id,
                filename,
                status,
                uploaded_at,
                recorded_at,
                location,
                last_completed_analysis_attempt_id,
                current_analysis_attempt_id,
                analysis_queued_at
            FROM recordings
            ORDER BY uploaded_at DESC
            """
        )

        rows = cursor.fetchall()

        return [dict(row) for row in rows]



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
