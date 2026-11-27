"""Versionierte SQLite-Schemamigrationen für den Backendstart."""

import sqlite3
from contextlib import closing
from pathlib import Path


def _migrate_to_v1(connection: sqlite3.Connection) -> None:
    """Legt das Schema an oder ergänzt den bisherigen unversionierten Bestand."""
    connection.execute("""
        CREATE TABLE IF NOT EXISTS recordings (
            id TEXT PRIMARY KEY,
            filename TEXT NOT NULL,
            file_path TEXT NOT NULL,
            status TEXT NOT NULL,
            uploaded_at TEXT NOT NULL
        )
        """)

    existing_columns = {
        row[1] for row in connection.execute("PRAGMA table_info(recordings)")
    }
    # Fehlende Metadaten bleiben in alten Datensätzen NULL.
    for column in (
        "last_successful_analysis_at",
        "last_completed_analysis_attempt_id",
        "current_analysis_attempt_id",
        "analysis_queued_at",
        "analysis_provenance",
        "recorded_at",
        "location",
    ):
        if column not in existing_columns:
            connection.execute(f"ALTER TABLE recordings ADD COLUMN {column} TEXT")

    connection.execute("""
        CREATE TABLE IF NOT EXISTS detections (
            id TEXT PRIMARY KEY,
            recording_id TEXT NOT NULL,
            species_name TEXT NOT NULL,
            start_seconds REAL NOT NULL,
            end_seconds REAL NOT NULL,
            confidence REAL NOT NULL,
            FOREIGN KEY (recording_id) REFERENCES recordings(id)
        )
        """)


# Index 0 migriert von Version 0 auf Version 1. Neue Migrationen werden angehängt.
_MIGRATIONS = (_migrate_to_v1,)


def migrate_database(db_path: Path) -> None:
    """Bringt die Datenbank unter der Backend-Instanzsperre auf den aktuellen Stand."""
    db_path.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(db_path)) as connection:
        current_version = connection.execute("PRAGMA user_version").fetchone()[0]
        latest_version = len(_MIGRATIONS)
        if not 0 <= current_version <= latest_version:
            raise RuntimeError(
                f"SQLite-Schemaversion {current_version} wird nicht unterstützt. "
                f"Diese Silvanus-Version unterstützt die Schemaversionen 0 bis {latest_version}."
            )

        for version in range(current_version + 1, latest_version + 1):
            with connection:
                connection.execute("BEGIN IMMEDIATE")
                _MIGRATIONS[version - 1](connection)
                connection.execute(f"PRAGMA user_version = {version}")
