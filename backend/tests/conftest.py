
import pytest
import time


@pytest.fixture(autouse=True)
def isolated_test_storage(tmp_path, monkeypatch):
    """Isoliert Dateispeicherung und Datenbank je Test."""

    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path / "recordings",
    )

    monkeypatch.setattr(
        "app.main.DB_PATH",
        tmp_path / "silvanus-test.db",
        raising=False,
    )


@pytest.fixture
def wait_for_analysis():
    """Wait explicitly; stopping the application no longer drains queued jobs."""
    from app import main
    from app.repositories.recording_repository import get_recording

    def wait(recording_id, status="done", timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            row = get_recording(main.DB_PATH, recording_id)
            if row is not None and row["status"] == status:
                return row
            time.sleep(0.01)
        pytest.fail(f"Recording {recording_id} did not reach {status}")

    return wait
