
import csv
import math
from pathlib import Path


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

    except (ValueError, TypeError, AttributeError) as exc:
        raise ValueError(
            f"Ungültiger Zeitwert: {time_string}"
        ) from exc


# Eine CSV-Zeile entspricht einem Modelltreffer. Die Sekunden seit Dateibeginn
# werden später in SQLite gespeichert und im Ergebnisdialog angezeigt.
def parse_birdnet_csv(csv_path: Path) -> list[dict]:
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

        # 1. Pflichtspalten überprüfen
        existing_columns = set(reader.fieldnames or [])

        missing_columns = required_columns - existing_columns

        if missing_columns:
            raise ValueError(
                "Fehlende Pflichtspalten: "
                + ", ".join(sorted(missing_columns))
            )

        # 2. Erkennungen verarbeiten
        for line_number, row in enumerate(reader, start=2):

            try:
                species_name = row["species_name"]

                start_seconds = time_to_seconds(
                    row["start_time"]
                )

                end_seconds = time_to_seconds(
                    row["end_time"]
                )

                confidence = float(row["confidence"])

                # 3. Confidence validieren
                if (
                    not math.isfinite(confidence)
                    or not 0 <= confidence <= 1
                ):
                    raise ValueError(
                        f"Ungültiger Confidence-Wert: {confidence}"
                    )

            except (
                ValueError,
                TypeError,
                AttributeError,
                KeyError,
            ) as exc:
                raise ValueError(
                    f"Ungültige Daten in Zeile {line_number}: {exc}"
                ) from exc

            # 4. Zeitintervall überprüfen
            if end_seconds <= start_seconds:
                raise ValueError(
                    f"Ungültiges Zeitintervall in Zeile {line_number}"
                )

            # 5. Gültige Erkennung übernehmen
            detections.append({
                "species_name": species_name,
                "start_seconds": start_seconds,
                "end_seconds": end_seconds,
                "confidence": confidence,
            })

    return detections
