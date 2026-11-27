import sqlite3
from contextlib import closing
from pathlib import Path

import pytest

from app.repositories.recording_repository import create_recording, get_recording, list_recordings
from app.repositories.schema_migrations import migrate_database


LEGACY_RECORDING = {
    "id": "recording-1",
    "filename": "forest.wav",
    "file_path": "recording-1.wav",
    "status": "done",
    "uploaded_at": "2026-10-20T10:00:00Z",
}
ANALYSIS_AND_CONTEXT = {
    "last_successful_analysis_at": "2026-10-20T11:00:00Z",
    "last_completed_analysis_attempt_id": "attempt-1",
    "current_analysis_attempt_id": None,
    "analysis_queued_at": None,
    "analysis_provenance": '{"model_id":"birdnet/acoustic","settings":{"top_k":5}}',
    "recorded_at": "2026-10-20T09:30:00Z",
    "location": "Waldrand",
}
DETECTION = ("detection-1", "recording-1", "Erithacus rubecula_European Robin", 0.0, 3.0, 0.91)


def seed_unversioned_database(db_path, extra_columns=()):
    stored = LEGACY_RECORDING | {
        name: ANALYSIS_AND_CONTEXT[name] for name in extra_columns
    }
    extra_definitions = "".join(f", {name} TEXT" for name in extra_columns)
    placeholders = ", ".join("?" for _ in stored)
    with closing(sqlite3.connect(db_path)) as connection, connection:
        connection.execute(f"""
            CREATE TABLE recordings (
                id TEXT PRIMARY KEY, filename TEXT NOT NULL,
                file_path TEXT NOT NULL, status TEXT NOT NULL,
                uploaded_at TEXT NOT NULL{extra_definitions}
            )
            """)
        connection.execute(f"INSERT INTO recordings VALUES ({placeholders})", tuple(stored.values()))
        connection.execute("""
            CREATE TABLE detections (
                id TEXT PRIMARY KEY, recording_id TEXT NOT NULL,
                species_name TEXT NOT NULL, start_seconds REAL NOT NULL,
                end_seconds REAL NOT NULL, confidence REAL NOT NULL,
                FOREIGN KEY (recording_id) REFERENCES recordings(id)
            )
            """)
        connection.execute("INSERT INTO detections VALUES (?, ?, ?, ?, ?, ?)", DETECTION)
    return stored


def test_fresh_database_gets_full_schema_and_version(tmp_path):
    db_path = tmp_path / "data" / "fresh.db"
    migrate_database(db_path)

    with closing(sqlite3.connect(db_path)) as connection:
        assert connection.execute("PRAGMA user_version").fetchone() == (1,)
        recording_columns = {row[1] for row in connection.execute("PRAGMA table_info(recordings)")}
        assert recording_columns == LEGACY_RECORDING.keys() | ANALYSIS_AND_CONTEXT.keys()
        detections_columns = {row[1] for row in connection.execute("PRAGMA table_info(detections)")}
        assert detections_columns == {
            "id", "recording_id", "species_name", "start_seconds", "end_seconds", "confidence",
        }
        foreign_key, = connection.execute("PRAGMA foreign_key_list(detections)").fetchall()
        assert foreign_key[2:5] == ("recordings", "recording_id", "id")


@pytest.mark.parametrize("extra_columns", [
    (),
    ("last_successful_analysis_at", "analysis_provenance", "location"),
    tuple(ANALYSIS_AND_CONTEXT),
], ids=["old", "partially-upgraded", "complete"])
def test_adopts_unversioned_recordings_and_detections(tmp_path, extra_columns):
    db_path = tmp_path / "legacy.db"
    stored = seed_unversioned_database(db_path, extra_columns)

    migrate_database(db_path)

    expected = dict.fromkeys(ANALYSIS_AND_CONTEXT) | stored
    assert get_recording(db_path, "recording-1") == expected
    with closing(sqlite3.connect(db_path)) as connection:
        assert connection.execute("PRAGMA user_version").fetchone() == (1,)
        assert connection.execute("SELECT * FROM detections").fetchall() == [DETECTION]


@pytest.fixture
def traced_sql(monkeypatch):
    statements = []
    original_connect = sqlite3.connect

    def connect(*args, **kwargs):
        connection = original_connect(*args, **kwargs)
        connection.set_trace_callback(statements.append)
        return connection

    monkeypatch.setattr(sqlite3, "connect", connect)
    return statements


def test_current_database_only_reads_version(prepared_database, traced_sql):
    traced_sql.clear()
    migrate_database(prepared_database)
    assert traced_sql == ["PRAGMA user_version"]


def test_recording_reads_only_select_data(prepared_database, traced_sql):
    create_recording(prepared_database, "one", "forest.wav", Path("one.wav"))
    traced_sql.clear()

    assert get_recording(prepared_database, "one")["id"] == "one"
    assert [recording["id"] for recording in list_recordings(prepared_database)] == ["one"]

    assert len(traced_sql) == 2
    assert all(statement.split(maxsplit=1)[0] == "SELECT" for statement in traced_sql)


def test_failed_version_write_rolls_back_schema_changes(tmp_path, monkeypatch):
    db_path = tmp_path / "legacy.db"
    seed_unversioned_database(db_path, ("analysis_provenance",))
    with closing(sqlite3.connect(db_path)) as connection:
        before = list(connection.iterdump())

    original_connect = sqlite3.connect

    def deny_version_update(action, name, value, database, origin):
        if action == sqlite3.SQLITE_PRAGMA and name == "user_version" and value is not None:
            return sqlite3.SQLITE_DENY
        return sqlite3.SQLITE_OK

    def connect(*args, **kwargs):
        connection = original_connect(*args, **kwargs)
        connection.set_authorizer(deny_version_update)
        return connection

    with monkeypatch.context() as patch:
        patch.setattr(sqlite3, "connect", connect)
        with pytest.raises(sqlite3.DatabaseError, match="not authorized"):
            migrate_database(db_path)

    with closing(sqlite3.connect(db_path)) as connection:
        assert connection.execute("PRAGMA user_version").fetchone() == (0,)
        assert list(connection.iterdump()) == before

    migrate_database(db_path)
    with closing(sqlite3.connect(db_path)) as connection:
        assert connection.execute("PRAGMA user_version").fetchone() == (1,)
