
import pytest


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
