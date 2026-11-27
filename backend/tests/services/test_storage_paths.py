# Prüft konfigurierbare Datenordner und die zulässige Auflösung gespeicherter WAV-Pfade.

from pathlib import Path
import stat
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from app.storage_paths import StoragePaths, resolve_recording_path
from app.repositories.recording_repository import create_recording
from app.repositories.schema_migrations import migrate_database
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.services.recordings.recording_deletion_service import delete_recording, RecordingDeletionConflict


# Der Test variiert das Arbeitsverzeichnis. Dadurch fällt auf, wenn relative
# Pfade versehentlich vom Startort des Terminals statt vom Projektordner abhängen.
def test_default_storage_is_relative_to_project_not_working_directory(tmp_path, monkeypatch):
    monkeypatch.delenv("SILVANUS_DATA_DIR", raising=False)
    monkeypatch.chdir(tmp_path)
    project = tmp_path / "project"
    paths = StoragePaths.from_environment(project)
    assert paths.data_dir == project / "data"
    assert paths.db_path == project / "data" / "silvanus.db"
    assert paths.upload_dir == project / "data" / "recordings"
    assert not paths.data_dir.exists()  # Configuration itself never creates data.


# Prüft, dass die konfigurierten Datenpfade für Datenbank und WAV zusammenpassen.
def test_configured_storage_applies_to_database_and_audio(tmp_path, monkeypatch):
    root = tmp_path / "external storage"
    monkeypatch.setenv("SILVANUS_DATA_DIR", str(root))
    paths = StoragePaths.from_environment(tmp_path / "project")
    assert paths.data_dir == root
    assert paths.db_path == root / "silvanus.db"
    assert paths.upload_dir == root / "recordings"


# Prüft die Ablehnung leerer oder mehrdeutiger Datenordner-Angaben.
@pytest.mark.parametrize("value", ["", "   ", "relative/data"])
def test_ambiguous_storage_configuration_is_rejected(tmp_path, monkeypatch, value):
    monkeypatch.setenv("SILVANUS_DATA_DIR", value)
    with pytest.raises(ValueError, match="SILVANUS_DATA_DIR"):
        StoragePaths.from_environment(tmp_path)


# Prüft die gemeinsame Pfadprüfung bei Analyse und Löschung fremder Dateien.
@pytest.mark.parametrize("stored", ["../r1.wav", "folder/r1.wav", r"folder\r1.wav", "r2.wav", "/outside/r1.wav", r"C:\old\recordings\r1.wav"])
def test_analysis_and_deletion_reject_unmanaged_paths(tmp_path, stored):
    directory = tmp_path / "recordings"
    directory.mkdir()
    audio = directory / "r1.wav"
    audio.write_bytes(b"must remain")
    db = tmp_path / "test.db"
    migrate_database(db)
    create_recording(db, "r1", "forest.wav", Path(stored))
    inference = Mock()
    service = RecordingAnalysisService(inference, db, directory)
    with pytest.raises(ValueError):
        service.analyze_recording("r1")
    inference.analyze.assert_not_called()
    with pytest.raises(RecordingDeletionConflict):
        delete_recording(db, directory, "r1")
    assert audio.read_bytes() == b"must remain"


# Prüft, dass ein alter absoluter Pfad zur aktuell verwalteten WAV weiterhin lesbar ist.
def test_current_managed_absolute_path_remains_compatible(tmp_path):
    expected = tmp_path / "r1.wav"
    assert resolve_recording_path(tmp_path, "r1", str(expected)) == expected


# Prüft, dass ein WAV-Dateiname im Aufnahmeordner keinen symbolischen Link durchläuft.
def test_relative_reference_does_not_follow_symlinks(tmp_path, monkeypatch):
    original = Path.lstat
    target = tmp_path / "r1.wav"

    # Simuliert bei der Dateiprüfung den Verzeichniseintrag eines symbolischen Links.
    def lstat(path, *args, **kwargs):
        if path == target:
            return SimpleNamespace(st_mode=stat.S_IFLNK)
        return original(path, *args, **kwargs)

    monkeypatch.setattr(Path, "lstat", lstat)
    with pytest.raises(ValueError):
        resolve_recording_path(tmp_path, "r1", "r1.wav")


# Prüft, dass ein Verzeichnis am erwarteten WAV-Pfad abgewiesen wird.
def test_relative_reference_rejects_a_directory(tmp_path):
    (tmp_path / "r1.wav").mkdir()
    with pytest.raises(ValueError):
        resolve_recording_path(tmp_path, "r1", "r1.wav")
