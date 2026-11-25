from typing import TypedDict


# Diese Angaben hält der Worker zusammen mit den Treffern fest. So lässt sich später
# vergleichen, mit welcher Modellversion und welchen Einstellungen zwei Aufnahmen analysiert wurden.
class AnalysisProvenance(TypedDict):
    model_id: str
    model_version: str
    package_version: str
    model_format: str
    runtime: str
    settings: dict


# Auch eine erfolgreiche Analyse ohne Treffer bringt die Herkunft ihrer Ergebnisse mit.
class AnalysisResult(TypedDict):
    detections: list[dict]
    provenance: AnalysisProvenance
