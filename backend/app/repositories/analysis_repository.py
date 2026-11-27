# Speichert fertige Analysen und liest Treffer samt Metadaten als konsistenten Stand.


import json
import sqlite3

from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4
from app.analysis_result import AnalysisProvenance


def complete_recording_analysis(
    db_path: Path,
    recording_id: str,
    detections: list[dict],
    analysis_attempt_id: str,
    *,
    provenance: AnalysisProvenance,
) -> int:
    """Schließt eine Analyse atomar ab."""

    completed_at = datetime.now(timezone.utc).isoformat()

    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute("PRAGMA foreign_keys = ON")

        # Status, Modellangaben und Treffer bilden einen Ergebnisstand. Scheitert ein
        # einziger Schreibschritt, rollt SQLite die ganze Transaktion zurück.
        with connection:

            # 1. Aufnahme erfolgreich abschließen
            cursor = connection.execute(
                """
                UPDATE recordings
                SET
                    status = 'done',
                    last_successful_analysis_at = ?,
                    analysis_provenance = ?,
                    last_completed_analysis_attempt_id = ?,
                    current_analysis_attempt_id = NULL,
                    analysis_queued_at = NULL
                WHERE id = ?
                  AND status = 'processing'
                  AND current_analysis_attempt_id = ?
                """,
                (
                    completed_at,
                    json.dumps(provenance, allow_nan=False),
                    analysis_attempt_id,
                    recording_id,
                    analysis_attempt_id,
                ),
            )


            # Nur laufende Analysen dürfen abgeschlossen werden
            if cursor.rowcount != 1:
                raise ValueError(
                    "Aufnahme nicht gefunden oder "
                    "nicht im Status processing mit dieser Analysekennung: "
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



def get_recording_analysis_snapshot(
    db_path: Path,
    recording_id: str,
) -> dict | None:
    """Liest Analyse-Metadaten und Erkennungen konsistent."""

    with closing(sqlite3.connect(db_path)) as connection:
        # Zwischen den beiden SELECTs könnte ein Worker fertig werden. BEGIN sorgt
        # dafür, dass Status und Treffer aus demselben Datenbankstand stammen.
        with connection:
            connection.execute("BEGIN")

            # 1. Analyse-Metadaten lesen
            recording = connection.execute(
                """
                SELECT status, last_successful_analysis_at, analysis_provenance
                FROM recordings
                WHERE id = ?
                """,
                (recording_id,),
            ).fetchone()

            if recording is None:
                return None

            # 2. Erkennungen innerhalb derselben
            #    Transaktion lesen
            rows = connection.execute(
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
            ).fetchall()

            detections = [
                {
                    "species_name": row[0],
                    "start_seconds": row[1],
                    "end_seconds": row[2],
                    "confidence": row[3],
                }
                for row in rows
            ]

            return {
                "status": recording[0],
                "last_successful_analysis_at": recording[1],
                "analysis_provenance": json.loads(recording[2]) if recording[2] is not None else None,
                "detections": detections,
            }
