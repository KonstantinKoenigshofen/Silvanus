# Prüft Analyseabschluss, Wiederholung und Schutz vor verspäteten Schreibvorgängen
# älterer Versuche.


import pytest
import sqlite3
from datetime import datetime
from unittest.mock import Mock

from tests.analysis_examples import analysis_result

from app.repositories.recording_repository import (
    get_recording,
)
from app.repositories.schema_migrations import migrate_database
from app.repositories.detection_repository import (
    create_detection,
    list_detections,
)
from app.repositories.analysis_job_repository import request_recording_analysis
from app.workers.analysis_worker import AnalysisWorker


# Prüft, dass der Worker einen erfolgreichen Auftrag samt Treffern in der Datenbank abschließt.
def test_worker_processes_recording_successfully(tmp_path):
    # Arrange: Datenbank vorbereiten
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Hochgeladene Aufnahme anlegen
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "uploaded",
                "2026-10-19T12:00:00+00:00",
            ),
        )

    # Simulierte BirdNET-Ergebnisse
    expected_detections = [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        },
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        },
    ]

    # RecordingAnalysisService simulieren
    analysis_service = Mock()
    analysis_service.analyze_recording.return_value = analysis_result(
        expected_detections
    )

    request_recording_analysis(
        db_path,
        recording_id,
        "attempt-worker",
        reanalyze=get_recording(db_path, recording_id)["status"] in ("done", "failed"),
    )

    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=db_path,
    )

    # Act: Aufnahme verarbeiten
    saved_count = worker.process_recording(recording_id, analysis_attempt_id="attempt-worker")

    # Assert 1: Anzahl gespeicherter Erkennungen
    assert saved_count == 2

    # Assert 2: AnalysisService wurde korrekt aufgerufen
    analysis_service.analyze_recording.assert_called_once_with(
        recording_id
    )

    # Assert 3: Ergebnisse stehen in SQLite
    saved_detections = list_detections(
        db_path,
        recording_id,
    )

    assert saved_detections == expected_detections

    # Assert 4: Status und Erfolgszeitpunkt
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "done"
    assert timestamp is not None
    assert datetime.fromisoformat(timestamp).tzinfo is not None



# Prüft, dass ein Fehler beim Rechnen den aktiven Versuch als fehlgeschlagen markiert.
def test_worker_marks_recording_failed_when_analysis_raises(
    tmp_path,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Hochgeladene Aufnahme anlegen
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "uploaded",
                "2026-10-19T12:00:00+00:00",
            ),
        )

    # BirdNET-Fehler simulieren
    analysis_service = Mock()
    analysis_service.analyze_recording.side_effect = (
        RuntimeError("BirdNET inference failed")
    )

    request_recording_analysis(
        db_path,
        recording_id,
        "attempt-worker",
        reanalyze=get_recording(db_path, recording_id)["status"] in ("done", "failed"),
    )

    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=db_path,
    )

    # Act: Worker muss den Fehler weitergeben
    with pytest.raises(
        RuntimeError,
        match="BirdNET inference failed",
    ):
        worker.process_recording(recording_id, analysis_attempt_id="attempt-worker")

    # Assert 1: BirdNET wurde aufgerufen
    analysis_service.analyze_recording.assert_called_once_with(
        recording_id
    )

    # Assert 2: Status wurde auf failed gesetzt
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "failed"

    # Assert 3: Keine erfolgreiche Analyse vorhanden
    assert timestamp is None

    # Assert 4: Keine Erkennungen gespeichert
    assert list_detections(db_path, recording_id) == []



# Prüft, dass der Worker einen bereits laufenden Versuch nicht erneut übernimmt.
def test_worker_rejects_already_processing_recording(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Aufnahme wird bereits verarbeitet
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "processing",
                "2026-10-19T12:00:00+00:00",
            ),
        )

    analysis_service = Mock()

    request_recording_analysis(
        db_path,
        recording_id,
        "attempt-worker",
        reanalyze=get_recording(db_path, recording_id)["status"] in ("done", "failed"),
    )

    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=db_path,
    )

    # Act: Zweiter Worker versucht dieselbe Aufnahme
    with pytest.raises(
        ValueError,
        match="Aufnahme kann nicht übernommen werden",
    ):
        worker.process_recording(recording_id, analysis_attempt_id="attempt-worker")

    # Assert 1: Keine zweite Analyse ausgeführt
    analysis_service.analyze_recording.assert_not_called()

    # Assert 2: Status bleibt processing
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "processing"
    assert timestamp is None



# Prüft die Wiederholung eines fehlgeschlagenen Altdatensatzes mit vorhandenen Ergebnissen.
def test_worker_retries_failed_legacy_recording_with_previous_results(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    old_timestamp = "2020-01-01T12:00:00+00:00"

    # Altbestand: frühere Ergebnisse bei inzwischen fehlgeschlagenem Versuch.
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
                "2020-01-01T10:00:00+00:00",
                old_timestamp,
            ),
        )

    # Ergebnis der vorherigen Analyse
    create_detection(
        db_path=db_path,
        recording_id=recording_id,
        species_name="Buteo buteo_Common Buzzard",
        start_seconds=0.0,
        end_seconds=3.0,
        confidence=0.93,
    )

    # Neue BirdNET-Ergebnisse simulieren
    new_detections = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.85,
        }
    ]

    analysis_service = Mock()
    analysis_service.analyze_recording.return_value = analysis_result(
        new_detections
    )

    request_recording_analysis(
        db_path,
        recording_id,
        "attempt-worker",
        reanalyze=get_recording(db_path, recording_id)["status"] in ("done", "failed"),
    )

    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=db_path,
    )

    # Act: Erneute Analyse starten
    saved_count = worker.process_recording(
        recording_id,
        analysis_attempt_id="attempt-worker",
    )

    # Assert 1: Analyse wurde ausgeführt
    assert saved_count == 1

    analysis_service.analyze_recording.assert_called_once_with(
        recording_id
    )

    # Assert 2: Alte Ergebnisse wurden ersetzt
    saved_detections = list_detections(
        db_path,
        recording_id,
    )

    assert saved_detections == new_detections

    # Assert 3: Status und Erfolgszeitpunkt aktualisiert
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "done"
    assert timestamp is not None

    assert datetime.fromisoformat(timestamp) > (
        datetime.fromisoformat(old_timestamp)
    )



# Prüft den erfolgreichen Abschluss eines neuen Versuchs nach einem früheren Fehlschlag.
def test_worker_retries_failed_recording_successfully(tmp_path):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"

    # Aufnahme mit vorheriger fehlgeschlagener Analyse
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """
            INSERT INTO recordings (
                id, filename, file_path,
                status, uploaded_at
            )
            VALUES (?, ?, ?, ?, ?)
            """,
            (
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "failed",
                "2026-10-19T12:00:00+00:00",
            ),
        )

    expected_detections = [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        }
    ]

    analysis_service = Mock()
    analysis_service.analyze_recording.return_value = analysis_result(
        expected_detections
    )

    request_recording_analysis(
        db_path,
        recording_id,
        "attempt-worker",
        reanalyze=get_recording(db_path, recording_id)["status"] in ("done", "failed"),
    )

    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=db_path,
    )

    # Act: Fehlgeschlagene Analyse wiederholen
    saved_count = worker.process_recording(
        recording_id,
        analysis_attempt_id="attempt-worker",
    )

    # Assert
    assert saved_count == 1

    analysis_service.analyze_recording.assert_called_once_with(
        recording_id
    )

    assert list_detections(
        db_path,
        recording_id,
    ) == expected_detections

    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "done"
    assert timestamp is not None
    assert datetime.fromisoformat(timestamp).tzinfo is not None



# Prüft, dass ein fehlgeschlagener Folgeversuch die früheren Treffer erhält.
def test_failed_reanalysis_preserves_previous_results(tmp_path):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    old_timestamp = "2026-10-18T12:00:00+00:00"

    # Aufnahme wurde zuvor erfolgreich analysiert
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
                "2026-10-18T10:00:00+00:00",
                old_timestamp,
            ),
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

    # BirdNET schlägt bei der Reanalyse fehl
    analysis_service = Mock()
    analysis_service.analyze_recording.side_effect = (
        RuntimeError("BirdNET inference failed")
    )

    request_recording_analysis(
        db_path,
        recording_id,
        "attempt-worker",
        reanalyze=get_recording(db_path, recording_id)["status"] in ("done", "failed"),
    )

    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=db_path,
    )

    # Act: Reanalyse starten
    with pytest.raises(
        RuntimeError,
        match="BirdNET inference failed",
    ):
        worker.process_recording(
            recording_id,
            analysis_attempt_id="attempt-worker",
        )

    # Assert 1: Analyse wurde versucht
    analysis_service.analyze_recording.assert_called_once_with(
        recording_id
    )

    # Assert 2: Alte Erkennungen bleiben erhalten
    assert list_detections(
        db_path,
        recording_id,
    ) == [old_detection]

    # Assert 3: Status failed, Erfolgszeitpunkt unverändert
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "failed"
    assert timestamp == old_timestamp


# Ein verspäteter Worker kann noch ein Ergebnis oder einen Fehler melden.
# Beides darf den inzwischen aktiven Versuch mit neuer Kennung nicht überschreiben.
@pytest.mark.parametrize("inference_fails", [False, True])
def test_stale_worker_cannot_complete_or_fail_a_newer_attempt(tmp_path, inference_fails):
    db_path = tmp_path / "stale.db"
    migrate_database(db_path)
    recording_id = "recording-stale"
    with sqlite3.connect(db_path) as connection:
        connection.execute(
            """INSERT INTO recordings
            (id, filename, file_path, status, uploaded_at,
             last_successful_analysis_at, last_completed_analysis_attempt_id)
            VALUES (?, ?, ?, ?, ?, ?, ?)""",
            (recording_id, "birds.wav", "birds.wav", "failed",
             "2026-10-20T10:00:00+00:00", "2026-10-20T11:00:00+00:00", "attempt-old"),
        )
    previous_detection = {
        "species_name": "Robin",
        "start_seconds": 0.0,
        "end_seconds": 3.0,
        "confidence": 0.9,
    }
    create_detection(db_path, recording_id, **previous_detection)
    request_recording_analysis(db_path, recording_id, "attempt-a", reanalyze=True)
    newer_state = None

    # Simuliert Erfolg oder Fehler eines alten Workers, während die Datenbank schon den neueren
    # Versuch kennt.
    def analyze(_recording_id):
        nonlocal newer_state
        # Simuliert einen verspäteten Worker, dessen Auftrag bereits ersetzt wurde.
        with sqlite3.connect(db_path) as connection:
            connection.execute(
                "UPDATE recordings SET current_analysis_attempt_id = ? WHERE id = ?",
                ("attempt-b", recording_id),
            )
        newer_state = get_recording(db_path, recording_id)
        if inference_fails:
            raise RuntimeError("Alter Worker fehlgeschlagen")
        return analysis_result([])

    service = Mock()
    service.analyze_recording.side_effect = analyze
    worker = AnalysisWorker(service, db_path)

    expected_error = RuntimeError if inference_fails else ValueError
    with pytest.raises(expected_error):
        worker.process_recording(recording_id, analysis_attempt_id="attempt-a")

    assert newer_state["status"] == "processing"
    assert newer_state["current_analysis_attempt_id"] == "attempt-b"
    assert get_recording(db_path, recording_id) == newer_state
    assert list_detections(db_path, recording_id) == [previous_detection]

