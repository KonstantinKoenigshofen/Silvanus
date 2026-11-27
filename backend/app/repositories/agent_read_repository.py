# Liest Aufnahmen und Analyseergebnisse für die Werkzeuge des Chat-Agenten aus SQLite.

import sqlite3
from contextlib import closing, contextmanager
from pathlib import Path
from typing import Any, Iterator


class AgentReadRepository:
    """Liest begrenzte Datenstände ohne Initialisierung oder Schemaänderungen."""

    # Merkt sich den Pfad der Datenbank, aus der der Agent später lesen darf.
    def __init__(self, db_path: Path):
        self._db_path = Path(db_path)

    # Öffnet eine Lesetransaktion, damit mehrere Abfragen denselben Datenstand sehen.
    @contextmanager
    def _snapshot(self) -> Iterator[sqlite3.Connection]:
        uri = self._db_path.resolve().as_uri() + "?mode=ro"
        # Die Verbindung öffnet SQLite im Lesemodus. Die Transaktion hält den Stand für
        # alle Abfragen dieser Seite fest, auch wenn der Worker gerade neue Treffer speichert.
        with closing(sqlite3.connect(uri, uri=True)) as connection:
            connection.row_factory = sqlite3.Row
            with connection:
                connection.execute("BEGIN")
                yield connection

    # Liest eine Seite der Aufnahmenliste und die Gesamtzahl aller Aufnahmen.
    def list_recordings(self, *, limit: int, offset: int) -> dict[str, Any]:
        with self._snapshot() as connection:
            total = connection.execute("SELECT COUNT(*) FROM recordings").fetchone()[0]
            # Auch große gültige Python-Offsets brauchen keine SQLite-Bindung.
            rows = []
            if offset < total:
                rows = connection.execute(
                    """
                    SELECT id, filename, status, uploaded_at, recorded_at, location,
                           last_successful_analysis_at, analysis_provenance
                    FROM recordings
                    ORDER BY uploaded_at DESC, id ASC
                    LIMIT ? OFFSET ?
                    """,
                    (limit, offset),
                ).fetchall()
            return {"recordings": [dict(row) for row in rows], "total": total}

    # Liest Metadaten, Trefferzahlen und eine gefilterte Ergebnisseite für eine Aufnahme.
    def get_recording_results(
        self,
        recording_id: str,
        *,
        min_confidence: float,
        limit: int,
        offset: int,
    ) -> dict[str, Any] | None:
        with self._snapshot() as connection:
            row = connection.execute(
                """
                SELECT id, filename, status, uploaded_at, recorded_at, location,
                       last_successful_analysis_at, analysis_provenance
                FROM recordings
                WHERE id = ?
                """,
                (recording_id,),
            ).fetchone()
            if row is None:
                return None

            recording = dict(row)
            total, matching = 0, 0
            detections = []
            # Gesamtzahl, Zahl oberhalb der Konfidenzschwelle und tatsächlich gelieferte
            # Seite beantworten drei verschiedene Fragen über dieselbe Aufnahme.
            if recording["last_successful_analysis_at"] is not None:
                counts = connection.execute(
                    """
                    SELECT COUNT(*),
                           COALESCE(SUM(CASE WHEN confidence >= ? THEN 1 ELSE 0 END), 0)
                    FROM detections
                    WHERE recording_id = ?
                    """,
                    (min_confidence, recording_id),
                ).fetchone()
                total, matching = counts[0], counts[1]
                if offset < matching:
                    detections = connection.execute(
                        """
                        SELECT species_name, start_seconds, end_seconds, confidence
                        FROM detections
                        WHERE recording_id = ? AND confidence >= ?
                        ORDER BY start_seconds ASC, end_seconds ASC,
                                 species_name ASC, id ASC
                        LIMIT ? OFFSET ?
                        """,
                        (recording_id, min_confidence, limit, offset),
                    ).fetchall()

            # Alle Werte sind vor dem Schließen der Lesetransaktion abgelöst.
            return {
                "recording": recording,
                "total_detections": total,
                "matching_detections": matching,
                "detections": [dict(detection) for detection in detections],
            }
