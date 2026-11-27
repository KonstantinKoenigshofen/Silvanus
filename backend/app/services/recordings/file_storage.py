# Schreibt hochgeladene Aufnahmen mit Größenlimit in den Audiospeicher.


from pathlib import Path
from typing import BinaryIO
from app.storage_paths import recording_file_name


class FileTooLargeError(ValueError):
    """Die hochgeladene Datei überschreitet das Größenlimit."""
    pass


def save_recording(
    audio_stream: BinaryIO,
    recording_id: str,
    upload_dir: Path,
    max_bytes: int,
) -> Path:
    """Speichert eine Audiodatei mit Größenbegrenzung."""

    upload_dir.mkdir(parents=True, exist_ok=True)

    # Die Aufnahme-ID ergibt einen eindeutigen Dateinamen. Der ursprüngliche Name
    # bleibt als Metadatum erhalten und kann bei mehreren Uploads gleich sein.
    file_path = upload_dir / recording_file_name(recording_id)

    audio_stream.seek(0)

    total_bytes = 0
    chunk_size = 1024 * 1024  # 1 MiB

    try:
        with file_path.open("wb") as destination:

            # Ein Block nach dem anderen begrenzt den Speicherbedarf auch bei großen WAV-Dateien.
            while chunk := audio_stream.read(chunk_size):

                total_bytes += len(chunk)

                if total_bytes > max_bytes:
                    raise FileTooLargeError(
                        "Die Datei überschreitet das Upload-Limit"
                    )

                destination.write(chunk)

    except Exception:
        # Unvollständige Datei bei Fehler entfernen
        file_path.unlink(missing_ok=True)
        raise

    return file_path
