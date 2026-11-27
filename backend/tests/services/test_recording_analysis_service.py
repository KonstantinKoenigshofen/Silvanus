# Prüft die Zuordnung von Aufnahme und WAV-Datei sowie Rückgabe und Fehler der
# Audioanalyse.


import pytest
import sqlite3
from unittest.mock import Mock

from tests.analysis_examples import analysis_result

from app.repositories.schema_migrations import migrate_database
from app.repositories.detection_repository import (
    list_detections,
)
from app.services.recordings.recording_analysis_service import (
    RecordingAnalysisService,
)


# Legt die Metadaten für eine Testaufnahme mit dem vorgegebenen Audiopfad an.
def insert_test_recording(db_path, recording_id, audio_path):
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
                str(audio_path),
                "uploaded",
                "2026-10-19T12:00:00+00:00",
            ),
        )





# Prüft die Fehlermeldung bei der Analyse einer unbekannten Aufnahme.
def test_analyze_unknown_recording(tmp_path):
    db_path = tmp_path / "test.db"
    migrate_database(db_path)

    birdnet_service = Mock()
    service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=db_path,
        upload_dir=tmp_path,
    )

    with pytest.raises(
        ValueError,
        match="Aufnahme nicht gefunden",
    ):
        service.analyze_recording("unknown-id")

    birdnet_service.analyze.assert_not_called()


# Prüft, wie der Dienst einen Fehler aus der BirdNET-Berechnung weitergibt.
def test_analyze_recording_handles_birdnet_failure(tmp_path):
    db_path = tmp_path / "test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    audio_path = tmp_path / f"{recording_id}.wav"

    insert_test_recording(
        db_path, recording_id, audio_path
    )

    birdnet_service = Mock()
    birdnet_service.analyze.side_effect = RuntimeError(
        "BirdNET analysis failed"
    )

    service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=db_path,
        upload_dir=tmp_path,
    )

    with pytest.raises(
        RuntimeError,
        match="BirdNET analysis failed",
    ):
        service.analyze_recording(recording_id)

    assert list_detections(db_path, recording_id) == []


# Prüft die Rückgabe einer erfolgreichen Analyse ohne erkannte Arten.
def test_analyze_recording_with_no_detections(tmp_path):
    db_path = tmp_path / "test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    audio_path = tmp_path / f"{recording_id}.wav"

    insert_test_recording(
        db_path, recording_id, audio_path
    )

    birdnet_service = Mock()
    birdnet_service.analyze.return_value = analysis_result([])

    service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=db_path,
        upload_dir=tmp_path,
    )

    detections = service.analyze_recording(recording_id)

    assert detections == analysis_result([])
    birdnet_service.analyze.assert_called_once_with(
        audio_path
    )
    assert list_detections(db_path, recording_id) == []



    
# Prüft, dass neue Treffer an den Aufrufer zurückgehen und die alten Daten zunächst erhalten
# bleiben.
def test_reanalysis_returns_new_results_without_saving(
    tmp_path,
):
    # Arrange
    db_path = tmp_path / "test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    audio_path = tmp_path / f"{recording_id}.wav"

    insert_test_recording(
        db_path,
        recording_id,
        audio_path,
    )

    first_results = [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        }
    ]

    second_results = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 3.0,
            "end_seconds": 6.0,
            "confidence": 0.78,
        }
    ]

    birdnet_service = Mock()
    birdnet_service.analyze.side_effect = [
        analysis_result(first_results),
        analysis_result(second_results),
    ]

    service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=db_path,
        upload_dir=tmp_path,
    )

    # Act: Erste Analyse
    first_detections = service.analyze_recording(
        recording_id
    )

    # Act: Erneute Analyse
    second_detections = service.analyze_recording(
        recording_id
    )

    # Assert: Jeder Aufruf liefert seine Ergebnisse
    assert first_detections == analysis_result(first_results)
    assert second_detections == analysis_result(second_results)

    # BirdNET wurde zweimal aufgerufen
    assert birdnet_service.analyze.call_count == 2

    # Der Service hat nichts in SQLite gespeichert
    assert list_detections(
        db_path,
        recording_id,
    ) == []



# Der Dienst soll die Treffer an seinen Aufrufer zurückgeben. Erst der Worker
# schließt den Versuch ab und ersetzt die Ergebnisse in SQLite.
def test_analyze_recording_returns_detections_without_saving(
    tmp_path,
):
    # Arrange
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    recording_id = "recording-123"
    audio_path = tmp_path / f"{recording_id}.wav"

    insert_test_recording(
        db_path,
        recording_id,
        audio_path,
    )

    expected_detections = [
        {
            "species_name": "Buteo buteo_Common Buzzard",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.93,
        }
    ]

    birdnet_service = Mock()
    birdnet_service.analyze.return_value = analysis_result(
        expected_detections
    )

    service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=db_path,
        upload_dir=tmp_path,
    )

    # Act
    detections = service.analyze_recording(recording_id)

    # Assert 1: Analyseergebnisse zurückgeben
    assert detections == analysis_result(expected_detections)

    # Assert 2: Richtigen Dateipfad verwenden
    birdnet_service.analyze.assert_called_once_with(
        audio_path
    )

    # Assert 3: Noch nichts in SQLite speichern
    saved_detections = list_detections(
        db_path,
        recording_id,
    )

    assert saved_detections == []
