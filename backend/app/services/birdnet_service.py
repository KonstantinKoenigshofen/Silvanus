

from pathlib import Path
from tempfile import TemporaryDirectory

from app.services.birdnet_parser import parse_birdnet_csv


class BirdNETService:
    """Führt BirdNET-Inferenz aus und verarbeitet die Ergebnisse."""

    def __init__(self, model):
        self.model = model

    def analyze(self, audio_path: Path) -> list[dict]:
        """Analysiert eine Audiodatei mit BirdNET."""

        with TemporaryDirectory() as temp_dir:
            csv_path = Path(temp_dir) / "predictions.csv"

            # Modell ausführen
            predictions = self.model.predict(
                str(audio_path),
                n_workers=1,
            )

            # Ergebnisse temporär speichern
            predictions.to_csv(str(csv_path))

            # Ergebnisse parsen und validieren
            return parse_birdnet_csv(csv_path)
