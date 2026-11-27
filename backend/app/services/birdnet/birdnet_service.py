# Führt die BirdNET-Analyse einer WAV-Datei aus und liefert Treffer samt Herkunftsdaten.



from importlib.metadata import version
from pathlib import Path
from tempfile import TemporaryDirectory

from app.services.birdnet.birdnet_parser import parse_birdnet_csv
from app.analysis_result import AnalysisResult


MODEL_TYPE = "acoustic"
MODEL_FORMAT = "tf"
MODEL_RUNTIME = "litert"


class BirdNETService:
    """Führt BirdNET-Inferenz aus und verarbeitet die Ergebnisse."""

    # Übernimmt das geladene Modell für die Vorhersagen auf WAV-Dateien.
    def __init__(self, model):
        self.model = model

    def analyze(self, audio_path: Path) -> AnalysisResult:
        """Analysiert eine Audiodatei mit BirdNET."""

        with TemporaryDirectory() as temp_dir:
            csv_path = Path(temp_dir) / "predictions.csv"

            # Explizite BirdNET-2.4-Optionen bilden zugleich den gespeicherten Stand.
            settings = {
                "n_workers": 1, "device": "CPU", "top_k": 5,
                "default_confidence_threshold": 0.1, "overlap_duration_s": 0.0,
                "bandpass_fmin": 0, "bandpass_fmax": 15000, "speed": 1.0,
                "apply_sigmoid": True, "sigmoid_sensitivity": 1.0,
                "apply_softmax": False, "half_precision": False,
                "custom_species_list": None, "custom_confidence_thresholds": None,
                "max_audio_duration_min": None,
            }
            # Dieselben Einstellungen, mit denen predict rechnet, wandern unten in provenance.
            # Damit ist auch bei einer leeren Trefferliste nachvollziehbar, wie sie entstanden ist.
            predictions = self.model.predict(str(audio_path), **settings)

            # Ergebnisse temporär speichern
            predictions.to_csv(str(csv_path))

            # Ergebnisse parsen und validieren
            return {
                "detections": parse_birdnet_csv(csv_path),
                "provenance": {
                    "model_id": f"birdnet/{MODEL_TYPE}",
                    "model_version": predictions.model_version,
                    "package_version": version("birdnet"),
                    "model_format": MODEL_FORMAT,
                    "runtime": MODEL_RUNTIME,
                    "settings": {**settings, "segment_duration_s": predictions.segment_duration_s},
                },
            }
