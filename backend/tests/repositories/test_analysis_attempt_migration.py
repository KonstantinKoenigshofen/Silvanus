# Prüft die Ergänzung der Versuchskennung in einer bestehenden SQLite-Datenbank.


import sqlite3

from contextlib import closing

from app.repositories.recording_repository import (
    list_recordings,
)
from app.repositories.schema_migrations import migrate_database


# Der Test beginnt mit dem alten Tabellenaufbau. Erst migrate_database darf
# die neue Spalte ergänzen, während die vorhandene Aufnahme erhalten bleibt.
def test_existing_database_gets_analysis_attempt_column(
    tmp_path,
):
    # Arrange:
    # Eine ältere Datenbank ohne Analysekennung.
    db_path = tmp_path / "legacy.sqlite"

    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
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
                    id,
                    filename,
                    file_path,
                    status,
                    uploaded_at
                )
                VALUES (?, ?, ?, ?, ?)
                """,
                (
                    "recording-123",
                    "forest.wav",
                    "forest.wav",
                    "done",
                    "2026-10-18T12:00:00Z",
                ),
            )

    # Act:
    # Die bestehende Datenbank aktualisieren.
    migrate_database(db_path)

    # Assert 1:
    # Die neue Spalte wurde angelegt.
    with closing(sqlite3.connect(db_path)) as connection:
        columns = {
            row[1]
            for row in connection.execute(
                "PRAGMA table_info(recordings)"
            )
        }

    assert "last_completed_analysis_attempt_id" in columns

    # Assert 2:
    # Die alte Aufnahme ist noch vorhanden.
    recordings = list_recordings(db_path)

    assert len(recordings) == 1
    assert recordings[0]["id"] == "recording-123"
    assert recordings[0]["filename"] == "forest.wav"
    assert recordings[0]["status"] == "done"

    # Assert 3:
    # Ältere Aufnahmen haben noch keine
    # gespeicherte Analysekennung.
    assert (
        recordings[0]["last_completed_analysis_attempt_id"]
        is None
    )
