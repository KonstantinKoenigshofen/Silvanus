# Definiert das gemeinsame Ergebnisformat für BirdNET, Worker und Treffer-API.

from typing import Annotated

from pydantic import AfterValidator, Field
from typing_extensions import TypedDict


def is_blank_species_name(name: object) -> bool:
    # Dart trimmt auch die BOM. Der gespeicherte Artname bleibt im Original erhalten.
    return isinstance(name, str) and not name.replace("\ufeff", "").strip()


def _validate_species_name(name: str) -> str:
    if is_blank_species_name(name):
        raise ValueError("Der Artname darf nicht leer sein")
    return name


class _AudioDetectionFields(TypedDict):
    species_name: Annotated[str, Field(strict=True), AfterValidator(_validate_species_name)]
    start_seconds: Annotated[float, Field(strict=True, allow_inf_nan=False, ge=0)]
    end_seconds: Annotated[float, Field(strict=True, allow_inf_nan=False)]
    confidence: Annotated[float, Field(strict=True, allow_inf_nan=False, ge=0, le=1)]


def _validate_time_interval(detection: _AudioDetectionFields) -> _AudioDetectionFields:
    if detection["end_seconds"] <= detection["start_seconds"]:
        raise ValueError("Ungültiges Zeitintervall. Das Ende muss nach dem Start liegen")
    return detection


AudioDetection = Annotated[_AudioDetectionFields, AfterValidator(_validate_time_interval)]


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
    detections: list[AudioDetection]
    provenance: AnalysisProvenance
