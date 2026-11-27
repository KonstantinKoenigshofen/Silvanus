# Verfolgt einen Analyseauftrag von der HTTP-Anfrage bis zu den gespeicherten Treffern.


import sqlite3
import wave
from datetime import datetime
from unittest.mock import Mock

from fastapi.testclient import TestClient

from app import config, main
from tests.analysis_examples import analysis_result

from app.repositories.schema_migrations import migrate_database
from app.repositories.detection_repository import (
    list_detections,
)


# Hier folgt der Test einem HTTP-Auftrag bis zu den gespeicherten Treffern.
# Die beiden Beobachtungen sind zeitlich getrennt, weil der Worker im Hintergrund rechnet.
def test_http_analysis_processes_recording_and_saves_results(
    tmp_path,
    monkeypatch,
    wait_for_analysis,
):
    # Arrange: Echte, isolierte SQLite-Datenbank
    db_path = tmp_path / "ecosense-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"
    audio_path = config.UPLOAD_DIR / f"{recording_id}.wav"
    audio_path.parent.mkdir(parents=True, exist_ok=True)

    # Eine kleine, gültige WAV-Datei erzeugen
    with wave.open(str(audio_path), "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(16000)
        audio.writeframes(b"\x00\x00" * 160)

    # Aufnahme in der Datenbank registrieren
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
                "2026-10-20T10:00:00+00:00",
            ),
        )

    # Definierte BirdNET-Erkennung
    expected_detections = [
        {
            "species_name": "Erithacus rubecula_European Robin",
            "start_seconds": 0.0,
            "end_seconds": 3.0,
            "confidence": 0.91,
        }
    ]

    analyzed_paths = []

    # Nur die ML-Inferenz simulieren
    # Liefert die erwarteten Modelltreffer, während Queue, Worker und Datenbank im Test regulär
    # arbeiten.
    def fake_birdnet_analyze(self, path):
        analyzed_paths.append(path)
        return analysis_result(expected_detections)

    monkeypatch.setattr(
        main.ProcessBirdNETService,
        "analyze",
        fake_birdnet_analyze,
    )

    # Das echte Modell darf nicht benötigt werden
    model_loader = Mock(
        side_effect=AssertionError(
            "Echtes BirdNET-Modell wurde geladen"
        )
    )

    monkeypatch.setattr(
        main.ProcessBirdNETService,
        "_start",
        model_loader,
    )

    # Act: Echte FastAPI-Anwendung starten
    with TestClient(main.app) as client:
        response = client.post(
            f"/recordings/{recording_id}/analyze",
            json={"reanalyze": False},
        )

        # API bestätigt die Annahme des Auftrags
        assert response.status_code == 202

        data = response.json()

        assert data["recording_id"] == recording_id
        assert data["status"] == "queued"

        # NEU: Der angenommene Analyseauftrag
        # besitzt eine eindeutige Kennung.
        assert isinstance(data["analysis_attempt_id"], str)
        assert data["analysis_attempt_id"]
        analysis_attempt_id = data["analysis_attempt_id"]
        wait_for_analysis(recording_id)


    # Die Verarbeitung wurde vor dem Shutdown ausdrücklich abgewartet.

    # Assert 1: Richtige Audiodatei analysiert
    assert analyzed_paths == [audio_path]

    # Assert 2: Erkennung in echter SQLite gespeichert
    saved_detections = list_detections(
        db_path,
        recording_id,
    )

    assert saved_detections == expected_detections

    # Assert 3: Status, Erfolgszeitpunkt und Analysekennung gespeichert
    with sqlite3.connect(db_path) as connection:
        status, timestamp, completed_attempt_id = connection.execute(
            """
            SELECT
                status,
                last_successful_analysis_at,
                last_completed_analysis_attempt_id
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    # Analyse wurde erfolgreich abgeschlossen
    assert status == "done"

    # Erfolgszeitpunkt wurde gespeichert
    assert timestamp is not None
    assert datetime.fromisoformat(timestamp).tzinfo is not None

    # NEU: Die abgeschlossene Analyse muss exakt
    # dieselbe Kennung besitzen wie der HTTP-202-Auftrag.
    assert completed_attempt_id == analysis_attempt_id


    # Assert 4: Kein echtes BirdNET-Modell geladen
    model_loader.assert_not_called()
