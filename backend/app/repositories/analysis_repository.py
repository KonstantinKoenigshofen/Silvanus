
import sqlite3

from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4


def complete_recording_analysis(
    db_path: Path,
    recording_id: str,
    detections: list[dict],
) -> int:
    """Schließt eine Analyse atomar ab."""

    completed_at = datetime.now(timezone.utc).isoformat()

    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute("PRAGMA foreign_keys = ON")

        # Alle Änderungen gehören zu einer Transaktion
        with connection:

            # 1. Aufnahme erfolgreich abschließen
            cursor = connection.execute(
                """
                UPDATE recordings
                SET
                    status = 'done',
                    last_successful_analysis_at = ?
                WHERE id = ?
                  AND status = 'processing'
                """,
                (completed_at, recording_id),
            )

            # Nur laufende Analysen dürfen abgeschlossen werden
            if cursor.rowcount != 1:
                raise ValueError(
                    "Aufnahme nicht gefunden oder "
                    "nicht im Status processing: "
                    f"{recording_id}"
                )

            # 2. Bisherige Erkennungen entfernen
            connection.execute(
                """
                DELETE FROM detections
                WHERE recording_id = ?
                """,
                (recording_id,),
            )

            # 3. Neue Erkennungen speichern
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
