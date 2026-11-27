# Speichert Analyseaufträge in SQLite und verwaltet ihre Statuswechsel und
# Wiederaufnahme.

import sqlite3
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path


def request_recording_analysis(
    db_path: Path,
    recording_id: str,
    analysis_attempt_id: str,
    *,
    reanalyze: bool = False,
) -> str | None:
    """Speichert einen Auftrag atomar und gibt seinen Vorstatus zurück."""
    if not isinstance(analysis_attempt_id, str) or not analysis_attempt_id.strip():
        raise ValueError("Eine Analysekennung ist erforderlich")

    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            # Vorstatus und Zustandswechsel gegen andere Anforderungen absichern.
            connection.execute("BEGIN IMMEDIATE")
            row = connection.execute(
                "SELECT status FROM recordings WHERE id = ?",
                (recording_id,),
            ).fetchone()

            # Die bestehende API-Option erlaubt nur die Wiederholung eines
            # Fehlversuchs. Erfolgreiche Ergebnisse werden nicht neu angefordert.
            allowed_statuses = ("failed",) if reanalyze else ("uploaded",)
            if row is None or row[0] not in allowed_statuses:
                return None

            previous_status = row[0]
            queued_at = datetime.now(timezone.utc).isoformat()
            connection.execute(
                """
                UPDATE recordings
                SET status = 'queued',
                    current_analysis_attempt_id = ?,
                    analysis_queued_at = ?
                WHERE id = ?
                """,
                (analysis_attempt_id, queued_at, recording_id),
            )

    return previous_status


def cancel_queued_analysis(
    db_path: Path,
    recording_id: str,
    analysis_attempt_id: str,
    previous_status: str,
) -> bool:
    """Nimmt nur einen noch wartenden Auftrag derselben Kennung zurück."""
    if previous_status not in ("uploaded", "done", "failed"):
        raise ValueError(f"Ungültiger Vorstatus: {previous_status}")

    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            cursor = connection.execute(
                """
                UPDATE recordings
                SET status = ?,
                    current_analysis_attempt_id = NULL,
                    analysis_queued_at = NULL
                WHERE id = ?
                  AND status = 'queued'
                  AND current_analysis_attempt_id = ?
                """,
                (previous_status, recording_id, analysis_attempt_id),
            )
            return cursor.rowcount == 1


def claim_queued_analysis(
    db_path: Path,
    recording_id: str,
    analysis_attempt_id: str,
) -> bool:
    """Übernimmt ausschließlich den angegebenen wartenden Auftrag."""
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            # Status und Versuchs-ID stehen zusammen im WHERE. So kann nur genau der
            # Worker den Auftrag übernehmen, dessen Kennung noch in der Datenbank steht.
            cursor = connection.execute(
                """
                UPDATE recordings
                SET status = 'processing'
                WHERE id = ?
                  AND status = 'queued'
                  AND current_analysis_attempt_id = ?
                """,
                (recording_id, analysis_attempt_id),
            )
            return cursor.rowcount == 1


def fail_recording_analysis(
    db_path: Path,
    recording_id: str,
    analysis_attempt_id: str,
) -> bool:
    """Schließt nur den eigenen laufenden Versuch als fehlgeschlagen ab."""
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            cursor = connection.execute(
                """
                UPDATE recordings
                SET status = 'failed',
                    last_completed_analysis_attempt_id = ?,
                    current_analysis_attempt_id = NULL,
                    analysis_queued_at = NULL
                WHERE id = ?
                  AND status = 'processing'
                  AND current_analysis_attempt_id = ?
                """,
                (analysis_attempt_id, recording_id, analysis_attempt_id),
            )
            return cursor.rowcount == 1


def recover_analysis_jobs(db_path: Path) -> list[dict]:
    """Bereinigt abgebrochene Versuche und liest wartende Aufträge beim Start.

    Der Aufrufer muss die exklusive Backend-Instanzsperre bereits halten.
    Erfolgreiche frühere Ergebnisse und ihre Zeitstempel bleiben erhalten.
    """
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            connection.execute("BEGIN IMMEDIATE")
            # Nach dem Neustart läuft kein alter Worker mehr. Ein unterbrochener Versuch
            # wird als fehlgeschlagen markiert. Gültige wartende Aufträge werden unten wieder ausgelesen.
            connection.execute(
                """
                UPDATE recordings
                SET status = 'failed',
                    last_completed_analysis_attempt_id = COALESCE(
                        CASE
                            WHEN TRIM(current_analysis_attempt_id) != ''
                            THEN current_analysis_attempt_id
                        END,
                        last_completed_analysis_attempt_id
                    ),
                    current_analysis_attempt_id = NULL,
                    analysis_queued_at = NULL
                WHERE status = 'processing'
                   OR (
                       status = 'queued'
                       AND (
                           current_analysis_attempt_id IS NULL
                           OR TRIM(current_analysis_attempt_id) = ''
                       )
                   )
                """
            )
            rows = connection.execute(
                """
                SELECT id, current_analysis_attempt_id
                FROM recordings
                WHERE status = 'queued'
                ORDER BY analysis_queued_at, id
                """
            ).fetchall()

    return [
        {"recording_id": row[0], "analysis_attempt_id": row[1]}
        for row in rows
    ]

