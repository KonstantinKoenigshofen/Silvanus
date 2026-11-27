# Stellt isolierte Datenordner und eine Wartehilfe für Hintergrundanalysen in pytest
# bereit.


import pytest
import time

from app.repositories.schema_migrations import migrate_database


# pytest wendet diese Fixture auf jeden Test an. API und Worker sehen dadurch
# eine temporäre Datenbank und schreiben keine Testaufnahmen in den echten Bestand.
@pytest.fixture(autouse=True)
def isolated_test_storage(tmp_path, monkeypatch):
    """Isoliert Dateispeicherung und Datenbank je Test."""

    db_path = tmp_path / "silvanus-test.db"
    monkeypatch.setattr(
        "app.config.UPLOAD_DIR",
        tmp_path / "recordings",
    )

    monkeypatch.setattr(
        "app.config.DB_PATH",
        db_path,
        raising=False,
    )
    return db_path


@pytest.fixture
def prepared_database(isolated_test_storage):
    """Bereitet die Testdatenbank für Aufrufe ohne App-Start vor."""
    migrate_database(isolated_test_storage)
    return isolated_test_storage


# Stellt eine Wartefunktion bereit, mit der Tests den Abschluss eines Hintergrundauftrags
# beobachten.
@pytest.fixture
def wait_for_analysis():
    """Wait explicitly; stopping the application no longer drains queued jobs."""
    from app import config
    from app.repositories.recording_repository import get_recording

    # Fragt den Datensatz wiederholt ab, bis die Aufnahme den erwarteten Status erreicht oder
    # die Frist endet.
    def wait(recording_id, status="done", timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            row = get_recording(config.DB_PATH, recording_id)
            if row is not None and row["status"] == status:
                return row
            time.sleep(0.01)
        pytest.fail(f"Recording {recording_id} did not reach {status}")

    return wait
