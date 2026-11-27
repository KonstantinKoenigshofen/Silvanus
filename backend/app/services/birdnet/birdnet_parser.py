# Liest BirdNET-Ergebnisse aus CSV, prüft die Werte und wandelt Zeitangaben in Sekunden
# um.


import csv
import math
from pathlib import Path

from pydantic import TypeAdapter, ValidationError

from app.analysis_result import AudioDetection


_detection_adapter = TypeAdapter(AudioDetection)


class BirdNETCsvError(ValueError):
    """Ein BirdNET-Export enthält ungültige Daten."""


def time_to_seconds(time_string: str) -> float:
    """Wandelt HH:MM:SS.ss in Sekunden um."""

    try:
        hours, minutes, seconds = time_string.split(":")

        hours = int(hours)
        minutes = int(minutes)
        seconds = float(seconds)

        # Prüfen, ob die Zeitangaben gültig sind
        if (
            hours < 0
            or not 0 <= minutes < 60
            or not math.isfinite(seconds)
            or not 0 <= seconds < 60
        ):
            raise ValueError("Ungültiger Zeitwert")

        return hours * 3600 + minutes * 60 + seconds

    except (ValueError, TypeError, AttributeError, OverflowError) as exc:
        raise ValueError(
            f"Ungültiger Zeitwert: {time_string}"
        ) from exc


# Eine CSV-Zeile entspricht einem Modelltreffer. Die Sekunden seit Dateibeginn
# werden später in SQLite gespeichert und im Ergebnisdialog angezeigt.
def parse_birdnet_csv(csv_path: Path) -> list[AudioDetection]:
    """Liest und validiert BirdNET-Ergebnisse."""

    detections = []

    required_columns = {
        "start_time",
        "end_time",
        "species_name",
        "confidence",
    }

    with csv_path.open(
        "r",
        encoding="utf-8-sig",
        newline="",
    ) as file:

        reader = csv.DictReader(file)

        existing_columns = set(reader.fieldnames or [])
        missing_columns = required_columns - existing_columns
        if missing_columns:
            raise BirdNETCsvError(
                "Fehlende Pflichtspalten: "
                + ", ".join(sorted(missing_columns))
            )

        for row in reader:
            try:
                detection = _detection_adapter.validate_python({
                    "species_name": row["species_name"],
                    "start_seconds": time_to_seconds(row["start_time"]),
                    "end_seconds": time_to_seconds(row["end_time"]),
                    "confidence": float(row["confidence"]),
                })
            except (TypeError, ValueError) as exc:
                if isinstance(exc, ValidationError):
                    error = exc.errors(include_input=False, include_url=False)[0]
                    field = ".".join(map(str, error["loc"]))
                    detail = f"{field}: {error['msg']}" if field else error["msg"]
                else:
                    detail = str(exc)
                raise BirdNETCsvError(
                    f"Ungültige Daten in Zeile {reader.line_num}: {detail}"
                ) from exc
            detections.append(detection)

    return detections
