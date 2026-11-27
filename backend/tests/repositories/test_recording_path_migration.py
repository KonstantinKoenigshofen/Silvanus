# Prüft, welche alten Audiopfade migriert werden und wie sich die Migration bei Fehlern
# verhält.

from contextlib import closing
from pathlib import Path
import sqlite3

import pytest

from app.repositories.recording_path_migration import migrate_recording_paths
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database


@pytest.fixture
def db(tmp_path):
    path = tmp_path / "silvanus.db"
    migrate_database(path)
    return path


# Legt einen Datensatz mit dem zu untersuchenden alten oder neuen Pfad an.
def seed_path(db, identifier, stored):
    create_recording(db, identifier, "original name.wav", Path(f"{identifier}.wav"))
    # Preserve text from another OS; Path() would rewrite POSIX paths on Windows.
    with closing(sqlite3.connect(db)) as connection:
        connection.execute("UPDATE recordings SET file_path=? WHERE id=?", (stored, identifier))
        connection.commit()


# Prüft die Umwandlung bekannter alter Pfadformen ohne Zugriff auf den früheren Speicherort.
@pytest.mark.parametrize("legacy", [
    r"C:\old computer\Silvanus\data\recordings\r1.wav",
    "C:/old/data/recordings/r1.wav",
    "/old/project/data/recordings/r1.wav",
    r"\\old-server\share\recordings\r1.wav",
])
def test_migration_accepts_known_legacy_layout_without_accessing_old_location(db, tmp_path, legacy):
    seed_path(db, "r1", legacy)
    before = get_recording(db, "r1")
    assert migrate_recording_paths(db, tmp_path / "recordings") == 1
    after = get_recording(db, "r1")
    assert after == {**before, "file_path": "r1.wav"}
    assert migrate_recording_paths(db, tmp_path / "recordings") == 0


# Prüft, dass unbekannte Pfadformen erhalten bleiben und für die Prüfung gemeldet werden.
@pytest.mark.parametrize("stored", [
    "/archive/r1.wav", "/old/recordings/r2.wav", "../recordings/r1.wav",
    "/old/../recordings/r1.wav", r"C:\old\..\recordings\r1.wav",
])
def test_unrecognized_paths_are_preserved_and_reported(db, tmp_path, caplog, stored):
    seed_path(db, "r1", stored)
    before = get_recording(db, "r1")
    assert migrate_recording_paths(db, tmp_path / "recordings") == 0
    assert get_recording(db, "r1") == before
    assert "r1" in caplog.text


# Eine Migration kann mehrere Pfade ändern. Der provozierte Fehler zeigt, ob
# SQLite auch die bis dahin erfolgreichen Änderungen gemeinsam zurücknimmt.
def test_path_migration_is_atomic_on_database_failure(db, tmp_path):
    for identifier in ("a", "b"):
        seed_path(db, identifier, f"/old/recordings/{identifier}.wav")
    with closing(sqlite3.connect(db)) as connection:
        connection.execute("CREATE TRIGGER fail_update BEFORE UPDATE ON recordings WHEN OLD.id='b' BEGIN SELECT RAISE(ABORT, 'test failure'); END")
        connection.commit()
    before = [get_recording(db, identifier) for identifier in ("a", "b")]
    with pytest.raises(sqlite3.Error):
        migrate_recording_paths(db, tmp_path / "recordings")
    assert [get_recording(db, identifier) for identifier in ("a", "b")] == before
