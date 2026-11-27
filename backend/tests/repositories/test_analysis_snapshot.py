# Prüft, ob der Ergebnisabruf auch bei parallelen Schreibvorgängen einen konsistenten
# Stand liefert.


import sqlite3
from contextlib import closing

from tests.analysis_examples import TEST_PROVENANCE

from app.repositories import analysis_repository
from app.repositories.schema_migrations import migrate_database
from app.repositories.detection_repository import (
    create_detection,
    list_detections,
)



# Prüft, dass Treffer und Status gemeinsam für dieselbe Aufnahme zurückgegeben werden.
def test_snapshot_returns_metadata_and_detections_together(
    tmp_path,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    previous_success = "2026-10-19T12:00:00+00:00"

    # Frühere Analyse war erfolgreich,
    # die letzte Reanalyse ist fehlgeschlagen.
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

    # Gespeichertes Ergebnis der früheren Analyse
    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    # Act: Metadaten und Erkennungen gemeinsam lesen
    snapshot = (
        analysis_repository.get_recording_analysis_snapshot(
            db_path=db_path,
            recording_id=recording_id,
        )
    )

    # Assert
    assert snapshot == {
        "status": "failed",
        "analysis_provenance": None,
        "last_successful_analysis_at": previous_success,
        "detections": [
            {
                "species_name": "Buteo buteo_Common Buzzard",
                "start_seconds": 0.0,
                "end_seconds": 3.0,
                "confidence": 0.93,
            }
        ],
    }



# Ein Schreibvorgang zwischen zwei Leseabfragen stellt die kritische Reihenfolge
# nach. Metadaten und Treffer müssen noch denselben Analysestand beschreiben.
def test_snapshot_stays_consistent_during_concurrent_write(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte Testdatenbank
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    old_timestamp = "2026-10-19T12:00:00+00:00"

    # WAL erlaubt einen Commit, während eine
    # andere Verbindung einen alten Snapshot liest.
    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute("PRAGMA journal_mode=WAL")

        with connection:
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
                    "2026-10-19T10:00:00+00:00",
                    old_timestamp,
                ),
            )

    # Der schreibende Worker besitzt den aktuellen Analyseversuch.
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            connection.execute(
                "UPDATE recordings SET current_analysis_attempt_id = ?, analysis_queued_at = ? WHERE id = ?",
                ("snapshot-attempt", "2026-10-19T13:00:00+00:00", recording_id),
            )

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

    new_detections = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.88,
        }
    ]

    # Originale SQLite-Funktion merken
    original_connect = sqlite3.connect
    writer_committed = False

    class InterleavingConnection(sqlite3.Connection):
        # Schiebt beim Lesen der Analysedaten einen konkurrierenden Schreibvorgang ein.
        def execute(self, sql, parameters=()):
            nonlocal writer_committed

            cursor = super().execute(sql, parameters)

            # Direkt NACH dem ersten SELECT neue
            # Analyseergebnisse in SQLite speichern.
            if (
                "SELECT status, last_successful_analysis_at"
                in sql
                and not writer_committed
            ):
                analysis_repository.complete_recording_analysis(
                    provenance=TEST_PROVENANCE,
                    db_path=db_path,
                    recording_id=recording_id,
                    detections=new_detections,
                    analysis_attempt_id="snapshot-attempt",
                )

                writer_committed = True

            return cursor

    # Öffnet die speziell für den zeitlich versetzten Datenbankzugriff vorbereitete Verbindung.
    def intercepted_connect(*args, **kwargs):
        return original_connect(
            *args,
            factory=InterleavingConnection,
            **kwargs,
        )

    # Nur für diesen Test SQLite-Verbindungen
    # mit unserer beobachtenden Klasse erzeugen.
    monkeypatch.setattr(
        analysis_repository.sqlite3,
        "connect",
        intercepted_connect,
    )

    # Act: Snapshot während des Schreibvorgangs lesen
    snapshot = (
        analysis_repository.get_recording_analysis_snapshot(
            db_path=db_path,
            recording_id=recording_id,
        )
    )

    # Assert 1: Schreibvorgang ist wirklich erfolgt
    assert writer_committed is True

    # Assert 2: Leser sieht den ALTEN Snapshot
    assert snapshot == {
        "status": "processing",
        "analysis_provenance": None,
        "last_successful_analysis_at": old_timestamp,
        "detections": [old_detection],
    }

    # Assert 3: Datenbank enthält inzwischen
    # tatsächlich die NEUEN Ergebnisse
    with closing(original_connect(db_path)) as connection:
        status = connection.execute(
            """
            SELECT status
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()[0]

    assert status == "done"

    assert list_detections(
        db_path,
        recording_id,
    ) == new_detections
