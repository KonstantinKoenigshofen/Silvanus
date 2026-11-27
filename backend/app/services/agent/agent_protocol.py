# Definiert den Austausch zwischen Chat-Agent und Sprachmodell sowie Quellen- und
# Fehlertypen.

import json
from dataclasses import dataclass
from typing import Any, Literal, Protocol


# Gemini kann einen Werkzeugaufruf anfordern. Die call_id verbindet die spätere
# Werkzeugantwort mit genau dieser Anforderung, auch bei mehreren Aufrufen in einer Runde.
@dataclass(frozen=True)
class ToolCall:
    call_id: str
    name: str
    arguments_json: str


# Hält einen Verlaufseintrag fest, etwa eine Frage, eine Modellnachricht oder eine
# Werkzeugantwort.
@dataclass(frozen=True)
class AgentMessage:
    role: Literal["system", "user", "assistant", "tool"]
    content: str = ""
    tool_calls: tuple[ToolCall, ...] = ()
    tool_call_id: str | None = None
    name: str | None = None
    model_context: str | None = None


# Beschreibt Namen, Zweck und Parameterschema eines Werkzeugs für das Sprachmodell.
@dataclass(frozen=True)
class ToolDefinition:
    name: str
    description: str
    parameters_json: str

    # Liest das Parameterschema eines Werkzeugs aus seiner gespeicherten JSON-Darstellung.
    @property
    def parameters(self) -> dict[str, Any]:
        return json.loads(self.parameters_json)


# Ein Modellschritt liefert entweder Werkzeugaufrufe oder den fertigen Text mit Quellenkennungen.
@dataclass(frozen=True)
class ModelTurn:
    answer: str | None = None
    source_ids: tuple[str, ...] = ()
    tool_calls: tuple[ToolCall, ...] = ()
    model_context: str | None = None


# AgentService benötigt nur diese complete-Methode. In Tests kann ein simuliertes
# Modell dieselben Schritte liefern wie der Gemini-Adapter.
class AgentModel(Protocol):
    # Beschreibt, wie ein Modell aus Nachrichten und Werkzeugen einen Antwortschritt erzeugt.
    async def complete(
        self,
        *,
        messages: tuple[AgentMessage, ...],
        tools: tuple[ToolDefinition, ...],
    ) -> ModelTurn: ...


# Hält den gelesenen Datenstand und seine Kennung als zitierbare Quelle fest.
@dataclass(frozen=True)
class AgentSource:
    source_id: str
    kind: Literal["recording_list", "recording", "detection"]
    data_json: str
    # Umfang dieser Quelle im gelesenen Snapshot, auch bei paginierten Listen.
    recording_ids: tuple[str, ...] = ()

    # Gibt den gespeicherten Quelleninhalt als Python-Daten zurück.
    @property
    def data(self) -> dict[str, Any]:
        return json.loads(self.data_json)

    # Erstellt die öffentliche Darstellung einer Quelle mit Kennung, Art und Daten.
    def to_dict(self) -> dict[str, Any]:
        return {"source_id": self.source_id, "kind": self.kind, "data": self.data}


# Bündelt die fertige Agentenantwort mit belegenden Quellen für die Chat-API.
@dataclass(frozen=True)
class AgentResponse:
    answer: str
    sources: tuple[AgentSource, ...]
    comparison_note: str | None = None

    # Stellt Antwort, zitierte Quellen und gegebenenfalls den Vergleichshinweis für die API
    # zusammen.
    def to_dict(self) -> dict[str, Any]:
        response = {"answer": self.answer, "sources": [source.to_dict() for source in self.sources]}
        if self.comparison_note is not None:
            response["comparison_note"] = self.comparison_note
        return response


class AgentServiceError(Exception):
    """Basistyp für die später in der Chat-API abzubildenden Fehler."""


# Kennzeichnet einen ungültigen Modellschritt oder eine ungültige Quellenangabe.
class AgentProtocolError(AgentServiceError):
    pass


# Kennzeichnet ein ausgeschöpftes Limit für Modellschritte oder Werkzeugaufrufe.
class AgentLimitError(AgentServiceError):
    pass


# Kennzeichnet eine Überschreitung des Zeitlimits für eine Chatfrage.
class AgentTimeoutError(AgentServiceError, TimeoutError):
    pass


# Meldet einen Fehler beim Aufruf des Sprachmodells.
class AgentModelError(AgentServiceError):
    pass


# Meldet, dass sich der gelesene Datenbestand während der Frage geändert hat.
class AgentDataChangedError(AgentServiceError):
    pass
