# Prüft Analyseanforderungen und die HTTP-Antworten bei Aufnahmekonflikten oder
# fehlender Queue.


import sqlite3
from unittest.mock import Mock
from unittest.mock import ANY

from fastapi.testclient import TestClient

from app import config, main
from app.repositories.schema_migrations import migrate_database


# Die Route soll den Auftrag annehmen, bevor ein Ergebnis vorliegt. Eine simulierte
# Queue macht sichtbar, welche Aufnahme-ID und Versuchs-ID die Route weitergibt.
def test_start_analysis_queues_uploaded_recording(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte Testdatenbank
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"

    # Bereits hochgeladene Aufnahme simulieren
    with sqlite3.connect(db_path) as connection:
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
                recording_id,
                "birds.wav",
                "data/recordings/birds.wav",
                "uploaded",
                "2026-10-20T10:00:00+00:00",
            ),
        )

    # Queue simulieren – kein echtes BirdNET nötig
    analysis_queue = Mock()
    analysis_queue.submit.return_value = True

    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        analysis_queue,
        raising=False,
    )

    client = TestClient(main.app)

    # Act: Analyse über HTTP anfordern
    response = client.post(
        f"/recordings/{recording_id}/analyze",
        json={"reanalyze": False},
    )

    # Assert 1: Auftrag wurde angenommen
    assert response.status_code == 202

    data = response.json()

    # Bisherige API-Felder prüfen
    assert data["recording_id"] == recording_id
    assert data["status"] == "queued"

    # NEU: Jeder Analyseauftrag erhält eine Kennung
    assert "analysis_attempt_id" in data
    assert isinstance(data["analysis_attempt_id"], str)
    assert data["analysis_attempt_id"]

    # Assert 2: Queue wurde korrekt aufgerufen
    analysis_queue.submit.assert_called_once_with(
        recording_id,
        analysis_attempt_id=response.json()["analysis_attempt_id"],
    )



# Prüft, dass ein Startversuch für eine unbekannte Aufnahme HTTP 404 ergibt.
def test_start_analysis_returns_404_for_missing_recording(
    tmp_path,
    monkeypatch,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    analysis_queue = Mock()
    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        analysis_queue,
        raising=False,
    )

    client = TestClient(main.app)

    # Act
    response = client.post(
        "/recordings/does-not-exist/analyze",
        json={"reanalyze": False},
    )

    # Assert
    assert response.status_code == 404
    assert response.json() == {
        "detail": "Aufnahme nicht gefunden",
    }

    # Keine ungültigen Aufträge einreihen
    analysis_queue.submit.assert_not_called()



# Prüft, dass die API einen Start im falschen Aufnahmestatus ablehnt.
def test_start_analysis_rejects_invalid_recording_status(
    tmp_path,
    monkeypatch,
):
    # Arrange
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"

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
                "2026-10-20T10:00:00+00:00",
            ),
        )

    analysis_queue = Mock()
    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        analysis_queue,
        raising=False,
    )

    client = TestClient(main.app)

    # Act: Reanalyse anfordern, obwohl
    # noch keine erste Analyse stattgefunden hat
    response = client.post(
        f"/recordings/{recording_id}/analyze",
        json={"reanalyze": True},
    )

    # Assert
    assert response.status_code == 409

    assert response.json() == {
        "detail": (
            "Analyse im Status 'uploaded' nicht erlaubt"
        ),
    }

    analysis_queue.submit.assert_not_called()


# Prüft, dass ein bereits wartender Auftrag nicht ein zweites Mal eingereiht wird.
def test_start_analysis_rejects_already_queued_recording(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte Datenbank
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"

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
                "2026-10-20T10:00:00+00:00",
            ),
        )

    # Queue simuliert einen bereits vorhandenen Auftrag
    analysis_queue = Mock()
    analysis_queue.submit.return_value = False

    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        analysis_queue,
        raising=False,
    )

    client = TestClient(main.app)

    # Act
    response = client.post(
        f"/recordings/{recording_id}/analyze",
        json={"reanalyze": False},
    )

    # Assert 1: Doppelter Auftrag wird abgelehnt
    assert response.status_code == 409

    assert response.json() == {
        "detail": "Analyseauftrag bereits eingereiht",
    }

    # Assert 2: Queue wurde korrekt angesprochen
    analysis_queue.submit.assert_called_once_with(
        recording_id,
        analysis_attempt_id=ANY,
    )



# Prüft die Rückmeldung HTTP 503, wenn der Server keine Queue bereitstellt.
def test_start_analysis_returns_503_when_queue_unavailable(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte Testdatenbank
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"

    # Eine gültige, hochgeladene Aufnahme anlegen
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
                "2026-10-20T10:00:00+00:00",
            ),
        )

    # Simulieren: Keine AnalysisQueue vorhanden
    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        None,
        raising=False,
    )

    client = TestClient(main.app)

    # Act
    response = client.post(
        f"/recordings/{recording_id}/analyze",
        json={"reanalyze": False},
    )

    # Assert
    assert response.status_code == 503

    assert response.json() == {
        "detail": "Analysewarteschlange nicht verfügbar",
    }

    # Aufnahme darf nicht versehentlich
    # den Status wechseln
    with sqlite3.connect(db_path) as connection:
        status = connection.execute(
            """
            SELECT status
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()[0]

    assert status == "uploaded"


# Prüft die Rückmeldung und den Datenbankstatus, wenn die Queue gerade beendet wird.
def test_start_analysis_returns_503_when_queue_is_stopping(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte Datenbank
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"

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
                "2026-10-20T10:00:00+00:00",
            ),
        )

    # Queue existiert, nimmt aber keine Aufträge mehr an
    analysis_queue = Mock()
    analysis_queue.submit.side_effect = RuntimeError(
        "AnalysisQueue wird heruntergefahren"
    )

    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        analysis_queue,
        raising=False,
    )

    client = TestClient(main.app)

    # Act
    response = client.post(
        f"/recordings/{recording_id}/analyze",
        json={"reanalyze": False},
    )

    # Assert 1: Backend meldet Nichtverfügbarkeit
    assert response.status_code == 503

    assert response.json() == {
        "detail": "Analysewarteschlange nicht verfügbar",
    }

    # Assert 2: Queue wurde tatsächlich angesprochen
    analysis_queue.submit.assert_called_once_with(
        recording_id,
        analysis_attempt_id=ANY,
    )

    # Assert 3: Aufnahme bleibt unverändert
    with sqlite3.connect(db_path) as connection:
        status = connection.execute(
            """
            SELECT status
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()[0]

    assert status == "uploaded"


# Prüft die Wiederholung eines fehlgeschlagenen älteren Datensatzes mit gespeicherten Treffern.
def test_start_analysis_retries_failed_legacy_recording_with_previous_results(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierte Testdatenbank
    db_path = tmp_path / "silvanus-test.db"
    migrate_database(db_path)

    monkeypatch.setattr(config, "DB_PATH", db_path)

    recording_id = "recording-123"
    previous_success = "2026-10-19T12:00:00+00:00"

    # Altbestand mit früherem Erfolg, dessen letzter Versuch fehlgeschlagen ist.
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

    # Queue simulieren
    analysis_queue = Mock()
    analysis_queue.submit.return_value = True

    monkeypatch.setattr(
        main.app.state,
        "analysis_queue",
        analysis_queue,
        raising=False,
    )

    client = TestClient(main.app)

    # Act: Reanalyse über HTTP anfordern
    response = client.post(
        f"/recordings/{recording_id}/analyze",
        json={"reanalyze": True},
    )

    # Assert 1: Auftrag angenommen
    assert response.status_code == 202

    data = response.json()

    # Bisherige API-Felder prüfen
    assert data["recording_id"] == recording_id
    assert data["status"] == "queued"

    # NEU: Jeder Analyseauftrag erhält eine Kennung
    assert "analysis_attempt_id" in data
    assert isinstance(data["analysis_attempt_id"], str)
    assert data["analysis_attempt_id"]

    # Assert 2: Gespeicherte Versuchskennung an die Queue weitergegeben
    analysis_queue.submit.assert_called_once_with(
        recording_id,
        analysis_attempt_id=response.json()["analysis_attempt_id"],
    )

    # Assert 3: Vor der tatsächlichen Verarbeitung
    # ist der neue Auftrag queued; der frühere Erfolgszeitpunkt bleibt erhalten
    with sqlite3.connect(db_path) as connection:
        status, timestamp = connection.execute(
            """
            SELECT status, last_successful_analysis_at
            FROM recordings
            WHERE id = ?
            """,
            (recording_id,),
        ).fetchone()

    assert status == "queued"
    assert timestamp == previous_success
