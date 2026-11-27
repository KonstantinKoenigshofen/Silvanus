"""Storage configuration and the shared recording filename contract."""
from dataclasses import dataclass
import os
from pathlib import Path, PurePosixPath, PureWindowsPath
import re
import stat


# Leitet aus einem gemeinsamen Datenordner die Pfade für SQLite und WAV-Dateien ab.
@dataclass(frozen=True)
class StoragePaths:
    data_dir: Path

    # Wählt den Datenordner aus der Umgebung oder verwendet den Standardordner im Projekt.
    @classmethod
    def from_environment(cls, project_root: Path):
        # SILVANUS_DATA_DIR kann Datenbank und Audiodateien zusammen an einen anderen Ort verlegen.
        configured = os.environ.get("SILVANUS_DATA_DIR")
        if configured is None:
            return cls(project_root.resolve() / "data")
        if not configured.strip():
            raise ValueError("SILVANUS_DATA_DIR darf nicht leer sein")
        directory = Path(configured).expanduser()
        if not directory.is_absolute():
            raise ValueError("SILVANUS_DATA_DIR muss ein absoluter Pfad sein")
        return cls(directory.resolve())

    # Liefert den Pfad zur SQLite-Datei innerhalb des gewählten Datenordners.
    @property
    def db_path(self) -> Path:
        return self.data_dir / "silvanus.db"

    # Liefert den Ordner, in dem Silvanus die WAV-Dateien verwaltet.
    @property
    def upload_dir(self) -> Path:
        return self.data_dir / "recordings"


# Erzeugt aus einer zulässigen Aufnahme-ID den Dateinamen im Aufnahmespeicher.
def recording_file_name(recording_id: str) -> str:
    if not isinstance(recording_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]+", recording_id):
        raise ValueError("Die Aufnahme-ID ist für den Dateispeicher nicht zulässig.")
    return f"{recording_id}.wav"


# Erkennt übergeordnete Pfadbestandteile in Windows- und POSIX-Schreibweise.
def contains_parent_reference(value: str) -> bool:
    return any(".." in kind(value).parts for kind in (PurePosixPath, PureWindowsPath))


# Ermittelt den zulässigen WAV-Pfad für diese Aufnahme im konfigurierten Datenordner.
def resolve_recording_path(upload_dir: Path, recording_id: str, stored_path: str) -> Path:
    """Resolve only this recording in the configured directory, never the CWD.

    Current-directory absolute paths remain readable for old data until the
    startup migration. Relocated absolute paths must be migrated first.
    """
    # Aus Ordner und Aufnahme-ID ergibt sich der erwartete Pfad. Der Datenbankwert
    # darf nur auf genau diese Datei verweisen.
    name = recording_file_name(recording_id)
    expected = Path(upload_dir).resolve() / name
    if not isinstance(stored_path, str) or contains_parent_reference(stored_path):
        raise ValueError("Der gespeicherte Audiopfad ist ungültig.")
    stored = Path(stored_path)
    if stored_path != name and not (stored.is_absolute() and stored == expected):
        raise ValueError("Die Audiodatei liegt nicht am erwarteten Speicherort.")
    # lstat prüft den Verzeichniseintrag selbst. Ein Link auf eine fremde Audiodatei wird so erkannt.
    try:
        mode = expected.lstat().st_mode
    except FileNotFoundError:
        return expected
    if not stat.S_ISREG(mode):
        raise ValueError("Am Speicherort liegt keine reguläre Audiodatei.")
    return expected
