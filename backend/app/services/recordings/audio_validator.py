# Prüft beim Upload, ob sich die empfangene Datei als WAV lesen lässt.


import wave
from typing import BinaryIO


class InvalidAudioError(ValueError):
    """Die hochgeladene Datei ist kein gültiges WAV-Audio."""
    pass


# Prüft Endung und WAV-Inhalt und spult den Stream für das anschließende Speichern zurück.
def validate_wav(
    filename: str | None,
    audio_stream: BinaryIO
) -> None:
    # Dateiendung überprüfen
    if not filename or not filename.lower().endswith(".wav"):
        raise InvalidAudioError(
            "Nur WAV-Dateien sind erlaubt"
        )

    # WAV-Struktur überprüfen
    try:
        with wave.open(audio_stream, "rb") as audio:
            if audio.getnframes() == 0:
                raise InvalidAudioError(
                    "Ungültige WAV-Datei"
                )

    except (wave.Error, EOFError, OSError) as exc:
        raise InvalidAudioError(
            "Ungültige WAV-Datei"
        ) from exc

    finally:
        # Beim Speichern wird derselbe Stream erneut gelesen. Zurückspulen
        # sorgt dafür, dass dabei auch der WAV-Header mitkopiert wird.
        audio_stream.seek(0)
