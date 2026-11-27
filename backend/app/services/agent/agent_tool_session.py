# Verwaltet Werkzeugaufrufe, gelesene Datenstände und zitierbare Quellen während einer
# Chatfrage.

import asyncio
import copy
import json
import math
from typing import Any, Literal

from app.services.agent.agent_protocol import (
    AgentDataChangedError,
    AgentProtocolError,
    AgentSource,
    ToolCall,
    ToolDefinition,
)
from app.services.agent.agent_read_tools import AgentReadTools, AgentRecordingNotFoundError
from app.services.agent.analysis_comparison import comparison_note


# Serialisiert Werkzeugdaten als JSON und weist nicht endliche Zahlen zurück.
def _json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, allow_nan=False)


_PAGE_PROPERTIES = {
    "limit": {"type": "integer", "minimum": 1, "maximum": 100},
    "offset": {"type": "integer", "minimum": 0},
}
# Diese Beschreibungen erhält das Modell. execute ordnet die zwei erlaubten Namen
# später den tatsächlichen Python-Methoden für den Datenbankzugriff zu.
TOOL_DEFINITIONS = (
    ToolDefinition(
        "list_recordings",
        "Liest eine Seite der Aufnahmeübersicht. has_more und total beachten.",
        _json({"type": "object", "properties": _PAGE_PROPERTIES, "additionalProperties": False}),
    ),
    ToolDefinition(
        "get_recording_results",
        "Liest gespeicherte Modellhinweise mit Quellen. Nulltreffer und none unterscheiden.",
        _json({
            "type": "object",
            "properties": {
                **_PAGE_PROPERTIES,
                "recording_id": {"type": "string", "minLength": 1},
                "min_confidence": {"type": "number", "minimum": 0, "maximum": 1},
            },
            "required": ["recording_id"],
            "additionalProperties": False,
        }),
    ),
)


# Weist JSON-Sonderwerte wie NaN beim Lesen der Werkzeugargumente zurück.
def _reject_constant(value: str) -> None:
    raise ValueError("Nicht endliche JSON-Zahl")


# Liest eine JSON-Zahl und erkennt auch einen Überlauf ins Unendliche.
def _finite_float(value: str) -> float:
    number = float(value)
    if not math.isfinite(number):
        raise ValueError("Nicht endliche JSON-Zahl")
    return number


# Baut ein JSON-Objekt auf und meldet doppelt vergebene Schlüssel.
def _unique_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Doppelter JSON-Schlüssel")
        result[key] = value
    return result


# Liest die Argumente eines Aufrufs und prüft erlaubte sowie erforderliche Felder.
def _arguments(raw: str, *, allowed: set[str], required: set[str]) -> dict[str, Any]:
    if not isinstance(raw, str) or len(raw) > 8000:
        raise ValueError("Ungültige Argumente")
    value = json.loads(
        raw, parse_constant=_reject_constant, parse_float=_finite_float,
        object_pairs_hook=_unique_object,
    )
    if not isinstance(value, dict) or not required <= value.keys() <= allowed:
        raise ValueError("Ungültige Argumente")
    return value


# Baut eine Fehlerantwort, die als Werkzeugergebnis ans Modell zurückgeht.
def _error(code: str, message: str) -> str:
    return _json({"ok": False, "error": {"code": code, "message": message}})


class AgentToolSession:
    """Werkzeugzugriff und Quellensnapshots genau eines Frageablaufs."""

    # Legt den Quellenspeicher für die Bearbeitung einer einzelnen Frage an.
    def __init__(self, read_tools: AgentReadTools):
        self._tools = read_tools
        self._sources: dict[str, AgentSource] = {}
        self._revisions: dict[str, dict] = {}
        self._list_total: int | None = None
        self.read_attempted = False

    # Prüft einen Werkzeugaufruf, liest die angeforderten Daten und liefert das Ergebnis als
    # JSON.
    async def execute(self, call: ToolCall) -> str:
        if call.name == "list_recordings":
            function = self._tools.list_recordings
            allowed, required = {"limit", "offset"}, set()
        elif call.name == "get_recording_results":
            function = self._tools.get_recording_results
            allowed = {"recording_id", "min_confidence", "limit", "offset"}
            required = {"recording_id"}
        else:
            return _error("unknown_tool", "Dieses Werkzeug ist nicht verfügbar.")

        try:
            arguments = _arguments(call.arguments_json, allowed=allowed, required=required)
        except (ValueError, TypeError, RecursionError):
            return _error("invalid_arguments", "Die Werkzeugargumente sind ungültig.")

        self.read_attempted = True
        try:
            # SQLite liest synchron. Im separaten Thread kann der Server währenddessen
            # weitere asynchrone Anfragen bearbeiten.
            result = await asyncio.to_thread(function, **arguments)
        except AgentRecordingNotFoundError:
            if arguments.get("recording_id") in self._revisions:
                raise AgentDataChangedError("Der Datenbestand hat sich während der Frage geändert.")
            return _error("recording_not_found", "Die Aufnahme wurde nicht gefunden.")
        except (ValueError, TypeError):
            return _error("invalid_arguments", "Die Werkzeugargumente sind ungültig.")
        except Exception:
            return _error("tool_failed", "Die Daten konnten gerade nicht gelesen werden.")

        try:
            content, sources, revisions, total = self._prepare(call.name, result)
        except AgentDataChangedError:
            raise
        except Exception:
            return _error("tool_failed", "Die Werkzeugdaten konnten nicht verarbeitet werden.")
        if len(content) > 64000:
            return _error("result_too_large", "Die Rückgabe ist zu groß. Bitte eine kleinere Seite anfragen.")
        # Nur tatsächlich gelieferte, vollständig serialisierte Daten belegen.
        self._sources, self._revisions, self._list_total = sources, revisions, total
        return content

    # Bereitet Werkzeugdaten und neue Quellen vor, bevor die Sitzung sie gemeinsam übernimmt.
    def _prepare(self, name: str, result: dict) -> tuple[str, dict, dict, int | None]:
        data = copy.deepcopy(result)
        sources = self._sources.copy()
        revisions = self._revisions.copy()
        total = self._list_total

        # Vergibt eine Quellenkennung und merkt sich die dazugehörigen Daten und Aufnahmen.
        def add(kind: Literal["recording_list", "recording", "detection"], values: dict,
                recording_ids: tuple[str, ...]) -> str:
            source_id = f"S{len(sources) + 1}"
            sources[source_id] = AgentSource(source_id, kind, _json(values), recording_ids)
            return source_id

        # Erstellt die Quelle einer Aufnahme und erkennt widersprüchliche Daten aus früheren
        # Abrufen.
        def recording_source(recording: dict, counts: dict | None = None) -> str:
            identifier = recording["id"]
            keys = ("filename", "status", "uploaded_at", "last_successful_analysis_at", "results_state",
                    "recorded_at", "location", "analysis_provenance")
            revision = {key: recording[key] for key in keys}
            # Wurde dieselbe Aufnahme in einer früheren Runde anders gelesen, würden sich
            # Aussagen auf zwei Datenstände stützen. In diesem Fall bricht die Sitzung ab.
            if identifier in revisions and revisions[identifier] != revision:
                raise AgentDataChangedError("Der Datenbestand hat sich während der Frage geändert.")
            revisions[identifier] = revision
            values = {"recording_id": identifier, **revision}
            if counts is not None:
                values.update({key: counts[key] for key in (
                    "total_detections", "matching_detections", "min_confidence",
                )})
            return add("recording", values, (identifier,))

        if name == "list_recordings":
            if total is not None and total != data["total"]:
                raise AgentDataChangedError("Der Datenbestand hat sich während der Frage geändert.")
            total = data["total"]
            data["source_id"] = add("recording_list", {
                "total": total,
                "limit": data["limit"],
                "offset": data["offset"],
                "returned_count": len(data["recordings"]),
                "has_more": data["has_more"],
            }, tuple(row["id"] for row in data["recordings"]))
            for recording in data["recordings"]:
                recording["source_id"] = recording_source(recording)
        else:
            source_id = recording_source(data["recording"], data)
            data["source_id"] = data["recording"]["source_id"] = source_id
            for detection in data["detections"]:
                detection["source_id"] = add("detection", {
                    **detection["source"],
                    "species_name": detection["species_name"],
                    "confidence": detection["confidence"],
                }, (data["recording"]["id"],))
        return _json({"ok": True, "data": data}), sources, revisions, total

    # Löst die zitierten Kennungen zu den tatsächlich gelieferten Quellen dieser Frage auf.
    def response_sources(self, source_ids: tuple[str, ...]) -> tuple[AgentSource, ...]:
        if type(source_ids) is not tuple or any(not isinstance(item, str) for item in source_ids):
            raise AgentProtocolError("Die Quellenangaben des Modells sind ungültig.")
        if len(set(source_ids)) != len(source_ids) or (self._sources and not source_ids):
            raise AgentProtocolError("Die Quellenangaben des Modells fehlen oder sind doppelt.")
        try:
            # Das Modell liefert nur Kennungen. Inhalt und Reihenfolge der zurückgegebenen
            # Belege ergeben sich aus der Auswahl und den zuvor registrierten Quellen.
            return tuple(self._sources[identifier] for identifier in source_ids)
        except KeyError as error:
            raise AgentProtocolError("Das Modell hat eine unbekannte Quelle angegeben.") from error

    # Vergleicht die Analysebedingungen der Aufnahmen, die in der Antwort zitiert werden.
    def comparison_note(self, sources: tuple[AgentSource, ...]) -> str | None:
        recording_ids = {identifier for source in sources for identifier in source.recording_ids}
        return comparison_note(self._revisions[identifier] for identifier in recording_ids)
