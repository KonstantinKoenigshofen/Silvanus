"""Convert known legacy paths under the exclusive backend startup lock."""
from contextlib import closing
import logging
from pathlib import Path, PurePosixPath, PureWindowsPath
import sqlite3

from app.storage_paths import contains_parent_reference, recording_file_name


logger = logging.getLogger(__name__)


# Ermittelt für bekannte alte Pfadformate den portablen WAV-Dateinamen.
def _portable_name(recording_id: str, stored: str, upload_dir: Path) -> str | None:
    try:
        name = recording_file_name(recording_id)
    except ValueError:
        return None
    if stored == name:
        return name
    if not isinstance(stored, str) or contains_parent_reference(stored):
        return None
    expected = upload_dir / name
    # Pure paths inspect text only, including a former Windows/UNC path on a
    # different OS. Never stat, open, move or delete anything at the old location.
    for kind in (PureWindowsPath, PurePosixPath):
        legacy = kind(stored)
        if legacy.is_absolute() and legacy.name == name and (
            legacy.parent.name.casefold() == "recordings" or legacy == kind(str(expected))
        ):
            return name
    return None


# Ältere Datenbanken können den absoluten Pfad vom ursprünglichen Rechner
# enthalten. Bei eindeutig zuordenbaren Einträgen genügt künftig der WAV-Dateiname.
def migrate_recording_paths(db_path: Path, upload_dir: Path) -> int:
    directory = Path(upload_dir).resolve()
    changed = 0
    with closing(sqlite3.connect(db_path)) as connection:
        with connection:
            connection.execute("BEGIN IMMEDIATE")
            rows = connection.execute("SELECT id, file_path FROM recordings ORDER BY id").fetchall()
            for recording_id, stored in rows:
                name = _portable_name(recording_id, stored, directory)
                if name is None:
                    logger.warning("Audiopfad für Aufnahme %s bleibt unverändert; manuelle Prüfung erforderlich.", recording_id)
                elif stored != name:
                    connection.execute("UPDATE recordings SET file_path=? WHERE id=?", (name, recording_id))
                    changed += 1
    if changed:
        logger.info("%s Audiopfade auf portable Dateikennungen umgestellt.", changed)
    return changed
