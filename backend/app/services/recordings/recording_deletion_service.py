"""Löscht Aufnahme und Ergebnisse mit wiederherstellbarer Dateiverschiebung."""
import logging
import sqlite3
import stat
from contextlib import closing
from pathlib import Path

from app.storage_paths import recording_file_name, resolve_recording_path


logger = logging.getLogger(__name__)
_STAGE_PREFIX = ".silvanus-delete-"


# Meldet, dass die zu löschende Aufnahme in SQLite fehlt.
class RecordingNotFoundError(LookupError):
    pass


# Kennzeichnet einen Aufnahme- oder Dateizustand, der die Löschung verhindert.
class RecordingDeletionConflict(ValueError):
    pass


# Meldet einen Speicherfehler beim Löschen der Aufnahme.
class RecordingDeletionError(RuntimeError):
    pass


# Bildet aus der Aufnahme-ID den regulären WAV-Pfad und den Zwischennamen fürs Löschen.
def _managed_paths(upload_dir: Path, recording_id: str) -> tuple[Path, Path]:
    try:
        name = recording_file_name(recording_id)
    except ValueError as exc:
        raise RecordingDeletionConflict(str(exc)) from exc
    directory = Path(upload_dir).resolve()
    return (
        directory / name,
        directory / f"{_STAGE_PREFIX}{recording_id}.wav",
    )


# Prüft, ob unter diesem Pfad eine reguläre Datei liegt, und erkennt problematische Dateitypen.
def _regular_or_missing(path: Path) -> bool:
    """lstat folgt auch einem dangling Symlink nicht."""
    try:
        info = path.lstat()
    except FileNotFoundError:
        return False
    if not stat.S_ISREG(info.st_mode):
        raise RecordingDeletionConflict("Am Speicherort liegt keine reguläre Audiodatei.")
    return True


# Prüft vor dem Löschen, ob der gespeicherte Pfad zur erwarteten WAV-Datei gehört.
def _validate_stored_path(stored_path: str, expected: Path) -> None:
    try:
        resolve_recording_path(expected.parent, expected.stem, stored_path)
    except (OSError, RuntimeError, TypeError, ValueError) as exc:
        raise RecordingDeletionConflict("Der gespeicherte Audiopfad ist ungültig.") from exc


# Entfernt den verbliebenen Dateirest einer bereits in der Datenbank abgeschlossenen Löschung.
def _cleanup_stage(stage: Path, recording_id: str) -> None:
    try:
        if _regular_or_missing(stage):
            stage.unlink()
    except (OSError, RecordingDeletionConflict):
        # Der DB-Commit ist bereits erfolgreich. Keine Metadaten wieder anlegen.
        # Beim nächsten Backendstart wird das Aufräumen erneut versucht.
        logger.warning(
            "Aufnahme %s ist gelöscht; temporäre Audiodatei konnte noch nicht "
            "entfernt werden. Aufräumen wird beim Backendstart wiederholt.",
            recording_id,
            exc_info=True,
        )


def delete_recording(db_path: Path, upload_dir: Path, recording_id: str) -> None:
    """Übersetzt Speicherfehler auch vor Transaktionsbeginn einheitlich."""
    try:
        _delete_recording(db_path, upload_dir, recording_id)
    except (OSError, sqlite3.Error) as exc:
        logger.exception("Speicherfehler beim Löschen der Aufnahme %s.", recording_id)
        raise RecordingDeletionError("Die Aufnahme konnte nicht gelöscht werden.") from exc


def _delete_recording(db_path: Path, upload_dir: Path, recording_id: str) -> None:
    """Serialisiert Löschen mit Analyseanforderungen über BEGIN IMMEDIATE.

    Vor dem Commit bleibt die WAV wiederherstellbar. Nach dem Commit ist die
    logische Löschung abgeschlossen; endgültiges Aufräumen ist nachholbar.
    """
    with closing(sqlite3.connect(db_path)) as connection:
        connection.execute("PRAGMA foreign_keys = ON")
        staged = False
        source = stage = None
        try:
            connection.execute("BEGIN IMMEDIATE")
            row = connection.execute(
                "SELECT status, current_analysis_attempt_id, file_path "
                "FROM recordings WHERE id = ?",
                (recording_id,),
            ).fetchone()
            if row is None:
                raise RecordingNotFoundError("Aufnahme nicht gefunden")
            status, attempt_id, stored_path = row
            if status not in ("uploaded", "done", "failed") or (
                attempt_id is not None and str(attempt_id).strip()
            ):
                raise RecordingDeletionConflict(
                    "Die Aufnahme hat eine wartende, laufende oder unbekannte Analyse "
                    "und kann derzeit nicht gelöscht werden."
                )

            source, stage = _managed_paths(upload_dir, recording_id)
            source_exists = _regular_or_missing(source)
            stage_exists = _regular_or_missing(stage)
            _validate_stored_path(stored_path, source)
            if stage_exists:
                raise RecordingDeletionConflict(
                    "Für diese Aufnahme liegt eine unterbrochene Löschung vor. "
                    "Bitte das Backend zur Wiederherstellung neu starten."
                )
            # SQLite kann ein Umbenennen im Dateisystem nicht zurückrollen. Unter dem
            # Zwischennamen lässt sich die WAV wiederherstellen, bis der Datenbank-Commit gelingt.
            if source_exists:
                staged = True
                source.rename(stage)

            connection.execute("DELETE FROM detections WHERE recording_id = ?", (recording_id,))
            connection.execute("DELETE FROM recordings WHERE id = ?", (recording_id,))
            connection.commit()
        except Exception as exc:
            # Noch unter derselben SQLite-Schreibsperre zurückverschieben.
            try:
                if staged and stage is not None and _regular_or_missing(stage):
                    if _regular_or_missing(source):
                        raise RecordingDeletionError("Die ursprüngliche Datei darf nicht überschrieben werden.")
                    stage.rename(source)
            except Exception:
                logger.exception(
                    "Audiodatei für Aufnahme %s konnte nicht zurückverschoben werden. "
                    "Die temporäre Datei bleibt zur Wiederherstellung beim Start erhalten.",
                    recording_id,
                )
            finally:
                connection.rollback()
            if isinstance(exc, (RecordingNotFoundError, RecordingDeletionConflict)):
                raise
            logger.exception("Löschen der Aufnahme %s wurde zurückgerollt.", recording_id)
            raise RecordingDeletionError("Die Aufnahme konnte nicht gelöscht werden.") from exc

    if staged:
        _cleanup_stage(stage, recording_id)


# Schließt unterbrochene Löschungen ab oder stellt die WAV wieder her, wenn der Datenbankeintrag
# noch existiert.
def recover_recording_deletions(db_path: Path, upload_dir: Path) -> None:
    """Wird unter der Backend-Instanzsperre vor dem Start der Queue aufgerufen."""
    directory = Path(upload_dir).resolve()
    if not directory.exists():
        return
    for candidate in sorted(directory.glob(f"{_STAGE_PREFIX}*.wav")):
        recording_id = candidate.name[len(_STAGE_PREFIX):-len(".wav")]
        source, stage = _managed_paths(directory, recording_id)
        if not _regular_or_missing(stage):
            continue
        with closing(sqlite3.connect(db_path)) as connection:
            try:
                connection.execute("BEGIN IMMEDIATE")
                row = connection.execute(
                    "SELECT file_path FROM recordings WHERE id = ?", (recording_id,)
                ).fetchone()
                # Nach einem Abbruch zeigt die Datenbank, welches Ende des Löschvorgangs fehlt.
                if row is None:
                    # Commit war abgeschlossen; nur der Dateirest fehlt noch.
                    _cleanup_stage(stage, recording_id)
                else:
                    # SQLite hat den abgebrochenen Löschversuch zurückgerollt.
                    _validate_stored_path(row[0], source)
                    if _regular_or_missing(source):
                        raise RecordingDeletionError(
                            "Widersprüchliche Audiodateien bei der Löschwiederherstellung; "
                            "keine Datei wurde überschrieben."
                        )
                    stage.rename(source)
                connection.commit()
            except Exception as exc:
                connection.rollback()
                raise RecordingDeletionError(
                    "Ein unterbrochener Löschvorgang konnte nicht wiederhergestellt werden."
                ) from exc
