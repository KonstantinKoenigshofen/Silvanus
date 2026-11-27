"""Sample output of a simulated inference run."""
from app.analysis_result import AnalysisResult, AnalysisProvenance

# Die simulierten Analysen liefern denselben Aufbau wie BirdNET. Tests können so
# auch bei null Treffern prüfen, ob Modell und Einstellungen mitgespeichert wurden.
TEST_PROVENANCE: AnalysisProvenance = {
    "model_id": "test/acoustic",
    "model_version": "1",
    "package_version": "1.0",
    "model_format": "test",
    "runtime": "test",
    "settings": {"default_confidence_threshold": 0.2},
}


# Baut aus beliebigen Testtreffern ein Analyseergebnis mit festgelegten Modellangaben.
def analysis_result(detections: list[dict]) -> AnalysisResult:
    return {"detections": detections, "provenance": TEST_PROVENANCE}
