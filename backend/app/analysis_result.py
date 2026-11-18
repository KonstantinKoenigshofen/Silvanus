from typing import TypedDict


class AnalysisProvenance(TypedDict):
    model_id: str
    model_version: str
    package_version: str
    model_format: str
    runtime: str
    settings: dict


class AnalysisResult(TypedDict):
    detections: list[dict]
    provenance: AnalysisProvenance
