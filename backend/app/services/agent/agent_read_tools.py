# Bereitet paginierte Aufnahmen und Erkennungen aus SQLite als Belege für den Chat auf.

import json
from pathlib import Path
from typing import Any, Literal, TypedDict

from app.repositories.agent_read_repository import AgentReadRepository


ResultsState = Literal["none", "current", "previous"]


# Bündelt Metadaten, Aufnahmestatus und Angaben zum letzten erfolgreichen Analysestand.
class RecordingSummary(TypedDict):
    id: str
    filename: str
    status: str
    uploaded_at: str
    recorded_at: str | None
    location: str | None
    analysis_provenance: dict | None
    last_successful_analysis_at: str | None
    results_state: ResultsState


# Verortet einen Treffer in der Aufnahme und im zugehörigen Analysestand.
class DetectionSource(TypedDict):
    recording_id: str
    filename: str
    start_seconds: float
    end_seconds: float
    last_successful_analysis_at: str
    results_state: Literal["current", "previous"]


# Verknüpft den erkannten Artnamen und die Konfidenz mit der Herkunft des Treffers.
class DetectionEvidence(TypedDict):
    species_name: str
    confidence: float
    source: DetectionSource


# Beschreibt eine Seite aus der Aufnahmenliste einschließlich Gesamtzahl.
class RecordingPage(TypedDict):
    recordings: list[RecordingSummary]
    total: int
    limit: int
    offset: int
    has_more: bool


# Beschreibt gefilterte Treffer einer Aufnahme samt Analysestand und Zählwerten.
class RecordingResultsPage(TypedDict):
    recording: RecordingSummary
    min_confidence: float
    total_detections: int
    matching_detections: int
    detections: list[DetectionEvidence]
    limit: int
    offset: int
    has_more: bool


class AgentRecordingNotFoundError(LookupError):
    """Die angefragte Aufnahme existiert im gelesenen Stand nicht."""


# Prüft, ob Größe und Startposition einer Ergebnisseite zulässig sind.
def _validate_page(limit: int, offset: int) -> None:
    if type(limit) is not int or not 1 <= limit <= 100:
        raise ValueError("limit muss eine ganze Zahl von 1 bis 100 sein.")
    if type(offset) is not int or offset < 0:
        raise ValueError("offset muss eine nicht negative ganze Zahl sein.")


# Prüft die Konfidenzschwelle und gibt sie als Zahl zwischen null und eins zurück.
def _validate_confidence(value: float) -> float:
    # Vor float() prüfen: auch NaN/Inf und riesige Integer bleiben ValueError.
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("min_confidence muss eine Zahl von 0 bis 1 sein.")
    if not 0 <= value <= 1:
        raise ValueError("min_confidence muss eine Zahl von 0 bis 1 sein.")
    return float(value)


# Formt einen Datenbankeintrag in die Aufnahmeübersicht für den Agenten um.
def _summary(recording: dict[str, Any]) -> RecordingSummary:
    # Die Uhrzeit des letzten Erfolgs unterscheidet eine Analyse mit null Treffern
    # von einer Aufnahme, für die bisher gar kein Ergebnis vorliegt.
    successful_at = recording["last_successful_analysis_at"]
    state: ResultsState = "none"
    provenance = None
    if successful_at is not None:
        state = "current" if recording["status"] == "done" else "previous"
        if recording["analysis_provenance"] is not None:
            provenance = json.loads(recording["analysis_provenance"])
    return {
        "id": recording["id"],
        "filename": recording["filename"],
        "status": recording["status"],
        "uploaded_at": recording["uploaded_at"],
        "recorded_at": recording["recorded_at"],
        "location": recording["location"],
        "analysis_provenance": provenance,
        "last_successful_analysis_at": successful_at,
        "results_state": state,
    }


class AgentReadTools:
    """Begrenzte Lesewerkzeuge für spätere Agentenaufrufe.

    Rückgaben enthalten Modellhinweise, keine bestätigten Arten oder Tierzahlen.
    Jede Seite ist ein eigener Snapshot; vor dem Zusammenführen mehrerer
    Ergebnisseiten muss der Aufrufer den Analysezeitpunkt vergleichen.
    """

    # Verbindet die Lesewerkzeuge mit dem Repository der gewählten Datenbank.
    def __init__(self, db_path: Path):
        self._repository = AgentReadRepository(db_path)

    # Liefert dem Agenten eine Seite der Aufnahmeübersicht samt Angaben zum Weiterblättern.
    def list_recordings(self, *, limit: int = 20, offset: int = 0) -> RecordingPage:
        _validate_page(limit, offset)
        snapshot = self._repository.list_recordings(limit=limit, offset=offset)
        recordings = [_summary(row) for row in snapshot["recordings"]]
        return {
            "recordings": recordings,
            "total": snapshot["total"],
            "limit": limit,
            "offset": offset,
            "has_more": offset + len(recordings) < snapshot["total"],
        }

    # Liefert Treffer einer Aufnahme mit Zeitfenstern, Quellenangaben und Filterzählungen.
    def get_recording_results(
        self,
        recording_id: str,
        *,
        min_confidence: float = 0.0,
        limit: int = 50,
        offset: int = 0,
    ) -> RecordingResultsPage:
        if not isinstance(recording_id, str) or not recording_id.strip():
            raise ValueError("Eine nicht leere Aufnahme-ID ist erforderlich.")
        _validate_page(limit, offset)
        threshold = _validate_confidence(min_confidence)
        snapshot = self._repository.get_recording_results(
            recording_id,
            min_confidence=threshold,
            limit=limit,
            offset=offset,
        )
        if snapshot is None:
            raise AgentRecordingNotFoundError("Aufnahme nicht gefunden.")

        recording = _summary(snapshot["recording"])
        detections: list[DetectionEvidence] = []
        successful_at = recording["last_successful_analysis_at"]
        if successful_at is not None:
            state: Literal["current", "previous"] = (
                "current" if recording["status"] == "done" else "previous"
            )
            # Zu jedem Treffer gehören die Aufnahme und die Sekunden innerhalb der WAV.
            # Mit diesen Angaben kann der Chat auf eine konkrete Stelle verweisen.
            for row in snapshot["detections"]:
                detections.append({
                    "species_name": row["species_name"],
                    "confidence": float(row["confidence"]),
                    "source": {
                        "recording_id": recording["id"],
                        "filename": recording["filename"],
                        "start_seconds": float(row["start_seconds"]),
                        "end_seconds": float(row["end_seconds"]),
                        "last_successful_analysis_at": successful_at,
                        "results_state": state,
                    },
                })

        return {
            "recording": recording,
            "min_confidence": threshold,
            "total_detections": snapshot["total_detections"],
            "matching_detections": snapshot["matching_detections"],
            "detections": detections,
            "limit": limit,
            "offset": offset,
            "has_more": offset + len(detections) < snapshot["matching_detections"],
        }
