"""Deletion contract, including SQLite/filesystem failure boundaries.

All storage is isolated by tests/conftest.py. No real BirdNET worker is started.
"""
import importlib
import logging
import os
import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from threading import Event
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.repositories.recording_repository import create_recording
from app.repositories.schema_migrations import migrate_database
from app.services.recordings import analysis_request_service


RECORDING_ID = "11111111-1111-4111-8111-111111111111"
OTHER_ID = "22222222-2222-4222-8222-222222222222"
AUDIO = b"the recording's original audio bytes"
OTHER_AUDIO = b"an unrelated recording must survive"


# Führt eine SQL-Anweisung in der Testdatenbank aus.
def _execute(storage, sql, parameters=()):
    with closing(sqlite3.connect(storage.db)) as connection:
        with connection:
            connection.execute(sql, parameters)


# Liest den gespeicherten Testbestand zum Vergleich vor und nach einem Löschversuch.
def _rows(storage):
    with closing(sqlite3.connect(storage.db)) as connection:
        return (
            connection.execute("SELECT * FROM recordings ORDER BY id").fetchall(),
            connection.execute("SELECT * FROM detections ORDER BY id").fetchall(),
        )


# Liest die Datenbankzeilen für die angegebene Aufnahme und ihre Treffer.
def _recording_rows(storage, recording_id):
    with closing(sqlite3.connect(storage.db)) as connection:
        return (
            connection.execute(
                "SELECT * FROM recordings WHERE id=?", (recording_id,)
            ).fetchall(),
            connection.execute(
                "SELECT * FROM detections WHERE recording_id=? ORDER BY id",
                (recording_id,),
            ).fetchall(),
        )


# Legt Aufnahme und zugehörige Beispieldaten für einen Löschfall an.
def _seed(storage, recording_id, path, *, status="uploaded", attempt=None):
    stored = Path(path.name) if path == storage.directory / f"{recording_id}.wav" else path
    create_recording(storage.db, recording_id, path.name, stored)
    _execute(
        storage,
        "UPDATE recordings SET status=?, current_analysis_attempt_id=?, "
        "last_completed_analysis_attempt_id='previous-success' WHERE id=?",
        (status, attempt, recording_id),
    )
    for index in range(2):
        _execute(
            storage,
            "INSERT INTO detections "
            "(id, recording_id, species_name, start_seconds, end_seconds, confidence) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (f"{recording_id}-{index}", recording_id, "Test Bird", index, index + 1, 0.8),
        )


# Die zweite Aufnahme dient als Kontrolle. Selbst wenn das Löschen der ersten
# mittendrin scheitert, müssen Datei und Daten der zweiten erhalten bleiben.
def _assert_other_unchanged(storage):
    assert _recording_rows(storage, OTHER_ID) == storage.other_rows
    assert storage.other_file.read_bytes() == OTHER_AUDIO


# Prüft, dass ein gescheiterter Löschversuch den ursprünglichen Zustand bewahrt.
def _assert_original_unchanged(storage, before):
    assert _rows(storage) == before
    assert storage.file.read_bytes() == AUDIO
    assert not storage.stage.exists()
    _assert_other_unchanged(storage)


# Prüft, dass nach dem Löschen die Zieldaten entfernt und die Kontrolldaten erhalten sind.
def _assert_deleted(storage):
    assert _recording_rows(storage, RECORDING_ID) == ([], [])
    assert not storage.file.exists()
    assert not storage.stage.exists()
    _assert_other_unchanged(storage)


# Richtet Testdatenbank, Audiodateien, Pfade und HTTP-Client für die Löschtests ein.
@pytest.fixture
def storage(tmp_path, monkeypatch):
    # Refuse to write if this file was accidentally run without our conftest.
    assert Path(config.DB_PATH).parent == tmp_path
    assert Path(config.UPLOAD_DIR) == tmp_path / "recordings"
    config.UPLOAD_DIR.mkdir(parents=True, exist_ok=True)
    migrate_database(config.DB_PATH)
    result = SimpleNamespace(
        db=Path(config.DB_PATH),
        directory=Path(config.UPLOAD_DIR),
        file=Path(config.UPLOAD_DIR) / f"{RECORDING_ID}.wav",
        other_file=Path(config.UPLOAD_DIR) / f"{OTHER_ID}.wav",
        stage=Path(config.UPLOAD_DIR) / f".silvanus-delete-{RECORDING_ID}.wav",
        tmp=tmp_path,
    )
    result.file.write_bytes(AUDIO)
    result.other_file.write_bytes(OTHER_AUDIO)
    _seed(result, RECORDING_ID, result.file)
    _seed(result, OTHER_ID, result.other_file, status="done")
    result.other_rows = _recording_rows(result, OTHER_ID)
    result.queue = Mock()
    result.queue.submit.return_value = True
    monkeypatch.setattr(main, "create_analysis_queue", lambda: result.queue)
    monkeypatch.setattr(main.app.state, "analysis_queue", result.queue, raising=False)
    # No context manager here: individual API cases must not run job recovery.
    result.client = TestClient(main.app, raise_server_exceptions=False)
    yield result
    result.client.close()


# Prüft die gemeinsame Löschung einer inaktiven Aufnahme, ihrer WAV und ihrer Treffer.
@pytest.mark.parametrize("status", ["uploaded", "done", "failed"])
def test_delete_inactive_recording_removes_audio_metadata_and_detections(storage, status):
    _execute(storage, "UPDATE recordings SET status=? WHERE id=?", (status, RECORDING_ID))
    response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 204
    assert response.content == b""
    _assert_deleted(storage)
    assert storage.client.get(f"/recordings/{RECORDING_ID}").status_code == 404
    storage.queue.submit.assert_not_called()


# Prüft HTTP 404 und einen unveränderten Bestand bei einer unbekannten Aufnahme-ID.
def test_delete_unknown_recording_returns_404_without_changing_any_data(storage):
    before = _rows(storage)
    response = storage.client.delete("/recordings/00000000-0000-4000-8000-000000000000")
    assert response.status_code == 404
    _assert_original_unchanged(storage, before)


# Prüft die Sperre für aktive Aufträge sowie unbekannte oder widersprüchliche Aufnahmestatus.
@pytest.mark.parametrize(
    ("status", "attempt"),
    [("queued", "queued-attempt"), ("processing", "running-attempt"),
     ("unexpected-state", None), ("done", "still-active-attempt")],
)
def test_delete_rejects_active_unknown_or_inconsistent_state(storage, status, attempt):
    _execute(
        storage,
        "UPDATE recordings SET status=?, current_analysis_attempt_id=? WHERE id=?",
        (status, attempt, RECORDING_ID),
    )
    before = _rows(storage)
    response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 409
    _assert_original_unchanged(storage, before)
    storage.queue.submit.assert_not_called()


# Prüft, dass ein vorhandener Datensatz auch bei schon fehlender WAV gelöscht werden kann.
def test_delete_allows_an_already_missing_managed_audio_file(storage):
    storage.file.unlink()
    response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 204
    _assert_deleted(storage)
    assert storage.client.delete(f"/recordings/{RECORDING_ID}").status_code == 404


# Prüft, dass ein fremder gespeicherter Pfad die Löschung der betreffenden Datei verhindert.
@pytest.mark.parametrize("wrong_path", ["foreign-directory", "another-recording"])
def test_delete_rejects_foreign_or_other_recording_path(storage, wrong_path):
    if wrong_path == "foreign-directory":
        foreign = storage.tmp / "archive" / f"{RECORDING_ID}.wav"
        foreign.parent.mkdir()
        foreign.write_bytes(b"archived audio must not be touched")
    else:
        foreign = storage.other_file
    foreign_bytes = foreign.read_bytes()
    _execute(storage, "UPDATE recordings SET file_path=? WHERE id=?", (str(foreign), RECORDING_ID))
    before = _rows(storage)
    response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 409
    _assert_original_unchanged(storage, before)
    assert foreign.read_bytes() == foreign_bytes


# Prüft, dass eine unzulässige Aufnahme-ID zu keinem Zugriff auf ihre Datei führt.
def test_delete_rejects_an_unsafe_recording_id_without_touching_its_file(storage):
    unsafe_id = "nested\\escape"
    nested = storage.directory / "nested" / "escape.wav"
    nested.parent.mkdir()
    nested.write_bytes(b"must remain")
    _seed(storage, unsafe_id, nested)
    before = _rows(storage)
    response = storage.client.delete("/recordings/nested%5Cescape")
    assert response.status_code == 409
    _assert_original_unchanged(storage, before)
    assert nested.read_bytes() == b"must remain"


# Prüft, dass Links weder als WAV noch als Zwischendatei akzeptiert werden, auch bei fehlendem
# Ziel.
@pytest.mark.parametrize("location", ["source", "stage"])
@pytest.mark.parametrize("dangling", [False, True])
def test_delete_rejects_source_and_stage_symlinks_including_dangling(storage, location, dangling):
    link = storage.file if location == "source" else storage.stage
    if location == "source":
        link.unlink()
    target = storage.tmp / "missing-target.wav" if dangling else storage.other_file
    try:
        link.symlink_to(target)
    except (OSError, NotImplementedError) as exc:
        pytest.skip(f"Creating symlinks is not permitted on this machine: {exc}")
    before = _rows(storage)
    link_target_before = link.readlink()
    response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 409
    assert _rows(storage) == before
    assert link.is_symlink()
    assert link.readlink() == link_target_before
    if dangling:
        assert not target.exists()
    if location == "stage":
        assert storage.file.read_bytes() == AUDIO
    _assert_other_unchanged(storage)


# Prüft die Ablehnung von Verzeichnissen und von verfügbaren speziellen Dateitypen.
def test_delete_rejects_directories_and_available_special_files(storage):
    # FIFO cases run on platforms that provide mkfifo. Never read their bytes.
    kinds = ["directory"] + (["fifo"] if hasattr(os, "mkfifo") else [])
    for location in ["source", "stage"]:
        for kind in kinds:
            invalid = storage.file if location == "source" else storage.stage
            if location == "source":
                invalid.unlink()
            if kind == "directory":
                invalid.mkdir()
            else:
                os.mkfifo(invalid)
            before = _rows(storage)
            response = storage.client.delete(f"/recordings/{RECORDING_ID}")
            assert response.status_code == 409, (location, kind)
            assert _rows(storage) == before
            assert invalid.exists()
            _assert_other_unchanged(storage)
            if kind == "directory":
                invalid.rmdir()
            else:
                invalid.unlink()
            if location == "source":
                storage.file.write_bytes(AUDIO)


# Prüft die Wiederherstellung von WAV und Treffern bei einem Fehler im SQL-Löschschritt.
def test_delete_restores_staged_audio_and_detections_when_sql_delete_fails(storage):
    _execute(
        storage,
        "CREATE TRIGGER refuse_recording_deletion BEFORE DELETE ON recordings "
        f"WHEN OLD.id='{RECORDING_ID}' "
        "BEGIN SELECT RAISE(ABORT, 'simulated delete failure'); END",
    )
    before = _rows(storage)
    response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 503
    _assert_original_unchanged(storage, before)


# Prüft die Wiederherstellung der WAV, wenn das endgültige Speichern der Transaktion scheitert.
def test_delete_restores_staged_audio_if_database_commit_fails(storage, monkeypatch):
    # Import inside the test so the RED run still collects against old code.
    service = importlib.import_module("app.services.recordings.recording_deletion_service")
    original_connect = sqlite3.connect
    failed_commit = Event()

    class FailingCommitConnection(sqlite3.Connection):
        # Löst beim Abschließen der Datenbanktransaktion den simulierten Speicherfehler aus.
        def commit(self):
            if storage.stage.is_file():
                failed_commit.set()
                raise sqlite3.OperationalError("simulated commit failure")
            return super().commit()

    # Öffnet für den Löschtest eine Verbindung, deren Commit gezielt fehlschlägt.
    def connect(*args, **kwargs):
        kwargs["factory"] = FailingCommitConnection
        return original_connect(*args, **kwargs)

    before = _rows(storage)
    with monkeypatch.context() as patch:
        patch.setattr(service.sqlite3, "connect", connect)
        response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert failed_commit.is_set(), "The fault must happen after staging, at COMMIT."
    assert response.status_code == 503
    _assert_original_unchanged(storage, before)


# Prüft die Fehlermeldung beim Umbenennen und den Erhalt von Audiodatei und Metadaten.
def test_delete_reports_rename_failure_without_changing_metadata_or_audio(storage, monkeypatch):
    original_rename, original_replace = os.rename, os.replace

    # Erzeugt einen Ersatz für die Verschiebeoperation, der das Scheitern nachstellen kann.
    def guarded(operation):
        # Simuliert einen Fehler beim Verschieben der Zielaufnahme und delegiert sonst an die
        # echte Operation.
        def move(source, target, *args, **kwargs):
            if Path(source) == storage.file:
                raise PermissionError("simulated locked audio file")
            return operation(source, target, *args, **kwargs)
        return move

    before = _rows(storage)
    with monkeypatch.context() as patch:
        patch.setattr(os, "rename", guarded(original_rename))
        patch.setattr(os, "replace", guarded(original_replace))
        response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 503
    _assert_original_unchanged(storage, before)


# Prüft, dass eine bestätigte Löschung gültig bleibt, wenn der Dateirest erst beim Neustart
# entfernt wird.
def test_delete_keeps_success_after_commit_and_recovers_failed_stage_cleanup(storage, monkeypatch, caplog):
    original_unlink = Path.unlink

    # Verhindert gezielt das Aufräumen der Zwischendatei, um den Neustartfall herzustellen.
    def unlink(path, *args, **kwargs):
        if path == storage.stage:
            raise PermissionError("simulated cleanup failure after COMMIT")
        return original_unlink(path, *args, **kwargs)

    caplog.clear()
    with monkeypatch.context() as patch, caplog.at_level(logging.WARNING):
        patch.setattr(Path, "unlink", unlink)
        response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert response.status_code == 204
    assert _recording_rows(storage, RECORDING_ID) == ([], [])
    assert not storage.file.exists()
    assert storage.stage.read_bytes() == AUDIO
    assert any(
        record.levelno >= logging.WARNING
        and (RECORDING_ID in record.getMessage() or storage.stage.name in record.getMessage())
        for record in caplog.records
    ), "Deferred cleanup must be logged with the affected recording or path."
    _assert_other_unchanged(storage)

    service = importlib.import_module("app.services.recordings.recording_deletion_service")
    service.recover_recording_deletions(storage.db, storage.directory)
    _assert_deleted(storage)


# Prüft, dass der Start unterbrochene Löschungen vor dem Anlaufen der Queue bereinigt.
@pytest.mark.parametrize("record_survives", [True, False])
def test_startup_recovers_interrupted_file_deletion_before_starting_the_queue(storage, record_survives):
    _execute(storage, "UPDATE recordings SET status='done' WHERE id=?", (RECORDING_ID,))
    storage.file.rename(storage.stage)
    if not record_survives:
        _execute(storage, "DELETE FROM detections WHERE recording_id=?", (RECORDING_ID,))
        _execute(storage, "DELETE FROM recordings WHERE id=?", (RECORDING_ID,))
    # An unrelated durable job proves recovery finishes before replay starts.
    _execute(
        storage,
        "UPDATE recordings SET status='queued', current_analysis_attempt_id='other-attempt' WHERE id=?",
        (OTHER_ID,),
    )
    storage.other_rows = _recording_rows(storage, OTHER_ID)
    before_target = _recording_rows(storage, RECORDING_ID)

    # Kontrolliert beim Start der Testqueue den bereits wiederhergestellten Dateizustand.
    def check_recovery_finished():
        assert not storage.stage.exists()
        assert _recording_rows(storage, RECORDING_ID) == before_target
        if record_survives:
            assert storage.file.read_bytes() == AUDIO
        else:
            assert not storage.file.exists()
        _assert_other_unchanged(storage)

    storage.queue.start.side_effect = check_recovery_finished
    with TestClient(main.app):
        check_recovery_finished()
    storage.queue.start.assert_called_once()
    storage.queue.submit.assert_called_once_with(OTHER_ID, analysis_attempt_id="other-attempt")
    _assert_other_unchanged(storage)


# Prüft, dass Löschen und gleichzeitiger Analysestart dieselbe Aufnahme konsistent behandeln.
def test_delete_serializes_with_a_concurrent_analysis_request(storage, monkeypatch):
    moved = Event()
    release = Event()
    analysis_entered = Event()
    original_rename, original_replace = os.rename, os.replace
    original_request = analysis_request_service.request_recording_analysis

    # Verpackt eine Verschiebeoperation, damit der Test sie nach dem Umbenennen anhalten kann.
    def guarded(operation):
        # Hält die Löschung an der Zwischendatei fest, bis der parallele Analyseaufruf begonnen
        # hat.
        def move(source, target, *args, **kwargs):
            result = operation(source, target, *args, **kwargs)
            if Path(source) == storage.file and Path(target) == storage.stage:
                moved.set()
                if not release.wait(timeout=5):
                    raise TimeoutError("Test did not release the staged deletion")
            return result
        return move

    # Signalisiert, dass der Analyseauftrag die SQLite-Schreibsperre anfordert.
    def observed_request(*args, **kwargs):
        analysis_entered.set()
        return original_request(*args, **kwargs)

    with monkeypatch.context() as patch, ThreadPoolExecutor(max_workers=2) as executor:
        patch.setattr(os, "rename", guarded(original_rename))
        patch.setattr(os, "replace", guarded(original_replace))
        deletion = executor.submit(storage.client.delete, f"/recordings/{RECORDING_ID}")
        try:
            assert moved.wait(timeout=5), "Deletion must reach staging while holding its DB transaction."
            # A second writer must be excluded throughout the filesystem stage.
            # This probes the DB lock directly rather than relying on sleeps.
            with closing(sqlite3.connect(storage.db, timeout=0)) as probe:
                with pytest.raises(sqlite3.OperationalError, match="locked"):
                    probe.execute("BEGIN IMMEDIATE")
            patch.setattr(analysis_request_service, "request_recording_analysis", observed_request)
            analysis = executor.submit(
                storage.client.post,
                f"/recordings/{RECORDING_ID}/analyze",
                json={"reanalyze": False},
            )
            assert analysis_entered.wait(timeout=5)
            assert not deletion.done()
        finally:
            release.set()
        deleted_response = deletion.result(timeout=10)
        analysis_response = analysis.result(timeout=10)
    assert deleted_response.status_code == 204
    assert analysis_response.status_code in (404, 409)
    storage.queue.submit.assert_not_called()
    _assert_deleted(storage)



# Prüft HTTP 503, wenn die Datenbankverbindung zum Löschen nicht geöffnet werden kann.
def test_delete_normalizes_opening_database_failure_to_503(storage, monkeypatch):
    service = importlib.import_module("app.services.recordings.recording_deletion_service")
    before = _rows(storage)
    connect = Mock(side_effect=sqlite3.OperationalError("simulated database open failure"))
    with monkeypatch.context() as patch:
        patch.setattr(service.sqlite3, "connect", connect)
        response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    connect.assert_called_once_with(storage.db)
    assert response.status_code == 503
    _assert_original_unchanged(storage, before)


# Prüft die öffentliche Fehlerantwort bei einem zusätzlichen Fehler während des Zurückrollens.
def test_delete_normalizes_rollback_failure_after_sql_error_to_503(storage, monkeypatch):
    service = importlib.import_module("app.services.recordings.recording_deletion_service")
    _execute(
        storage,
        "CREATE TRIGGER refuse_recording_deletion_before_rollback "
        "BEFORE DELETE ON recordings "
        f"WHEN OLD.id='{RECORDING_ID}' "
        "BEGIN SELECT RAISE(ABORT, 'simulated SQL error before rollback'); END",
    )
    before = _rows(storage)
    original_connect = sqlite3.connect
    rollback_attempted = Event()

    class FailingRollbackConnection(sqlite3.Connection):
        # Simuliert, dass auch das Zurückrollen der fehlgeschlagenen Löschtransaktion scheitert.
        def rollback(self):
            rollback_attempted.set()
            raise sqlite3.OperationalError("simulated explicit rollback failure")

    # Öffnet die Testverbindung mit dem absichtlich gestörten Rollback.
    def connect(*args, **kwargs):
        kwargs["factory"] = FailingRollbackConnection
        return original_connect(*args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(service.sqlite3, "connect", connect)
        response = storage.client.delete(f"/recordings/{RECORDING_ID}")
    assert rollback_attempted.is_set()
    assert response.status_code == 503
    # Closing the connection still rolls back its uncommitted SQL transaction;
    # the WAV must have been restored before the explicit rollback was attempted.
    _assert_original_unchanged(storage, before)
