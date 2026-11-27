# Übersetzt das Agentenprotokoll in HTTP-Aufrufe an Gemini und wertet die
# Modellantworten aus.

import asyncio
import json
import os
from typing import Any

import httpx

from app.services.agent.agent_protocol import (
    AgentMessage, AgentModelError, ModelTurn, ToolCall, ToolDefinition,
)


DEFAULT_MODEL = "gemini-3.5-flash-lite"
_ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/interactions"
_PUBLIC_ERROR = "Gemini konnte die Frage gerade nicht bearbeiten."
_FORMAT_INSTRUCTIONS = """
Gib deine Endantwort als JSON mit genau answer (Text) und source_ids (Liste von
Quellenkennungen) aus. Werkzeuganforderungen erfolgen über Function Calling.
Lies vor deiner Endantwort die benötigten gespeicherten Daten. Verwende nur
Quellenkennungen, die in den Werkzeugantworten tatsächlich geliefert wurden.
"""
# Größen prüfen wir nach dem Empfang. Große Arraygrenzen können Geminis
# Schema-Compiler überlasten; hier beschreiben wir nur die Antwortstruktur.
_ANSWER_SCHEMA = {
    "type": "object",
    "properties": {
        "answer": {"type": "string"},
        "source_ids": {
            "type": "array", "items": {"type": "string"},
        },
    },
    "required": ["answer", "source_ids"],
    "additionalProperties": False,
}


# Erzeugt für den Gemini-Austausch JSON mit lesbaren Umlauten und endlichen Zahlen.
def _json(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, allow_nan=False)


# Erkennt doppelte Feldnamen beim Einlesen einer Modellantwort.
def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Doppelter JSON-Schlüssel")
        result[key] = value
    return result


# Verwirft nicht standardkonforme Zahlenwerte beim Lesen von JSON.
def _reject_constant(value):
    raise ValueError("Nicht endliche JSON-Zahl")


# Liest JSON und prüft, ob sich seine Inhalte mit endlichen Zahlen darstellen lassen.
def _load_json(raw: str):
    result = json.loads(raw, object_pairs_hook=_unique_object, parse_constant=_reject_constant)
    # Auch ein überlaufender JSON-Float wie 1e999 ist nicht endlich.
    _json(result)
    return result


# Prüft, ob eine Kennung als nicht leerer Text innerhalb der Längengrenze vorliegt.
def _identifier(value) -> bool:
    return isinstance(value, str) and bool(value.strip()) and len(value) <= 200


# Übersetzt Geminis Funktionsaufrufe in die Werkzeugaufrufe von Silvanus.
def _calls(steps: list[dict]) -> tuple[ToolCall, ...]:
    result = []
    seen = set()
    for step in steps:
        if not isinstance(step, dict) or step.get("type") not in {
            "thought", "function_call", "model_output",
        }:
            raise ValueError("Unerwarteter Modellschritt")
        if step.get("error"):
            raise ValueError("Fehlgeschlagener Modellschritt")
        if step["type"] != "function_call":
            continue
        call_id, name, arguments = step.get("id"), step.get("name"), step.get("arguments")
        if (
            not _identifier(call_id) or call_id in seen or not _identifier(name)
            or not isinstance(arguments, dict)
        ):
            raise ValueError("Ungültiger Werkzeugaufruf")
        seen.add(call_id)
        result.append(ToolCall(call_id, name, _json(arguments)))
    return tuple(result)


# Der Agent kennt Rollen und Werkzeugaufrufe, Gemini erwartet einzelne Schritte.
# Beim Übersetzen des Verlaufs muss jedes Werkzeugergebnis seinem Aufruf zugeordnet bleiben.
def _history(messages: tuple[AgentMessage, ...]) -> tuple[str, list[dict]]:
    if (
        len(messages) < 2 or messages[0].role != "system"
        or messages[1].role != "user"
    ):
        raise ValueError("Systemanweisung und Frage fehlen")
    history = []
    pending = {}
    for message in messages[1:]:
        if message.role == "user" and not pending:
            history.append({
                "type": "user_input", "content": [{"type": "text", "text": message.content}],
            })
        elif message.role == "assistant" and not pending:
            context = message.model_context
            if not isinstance(context, str) or not 0 < len(context) <= 256000:
                raise ValueError("Gemini-Verlaufsdaten fehlen")
            steps = _load_json(context)
            if not isinstance(steps, list):
                raise ValueError("Ungültige Gemini-Verlaufsdaten")
            calls = _calls(steps)
            if not calls or calls != message.tool_calls:
                raise ValueError("Verlaufsdaten passen nicht zu den Werkzeugaufrufen")
            pending = {call.call_id: call.name for call in calls}
            history.extend(steps)
        elif (
            message.role == "tool" and message.tool_call_id in pending
            and pending[message.tool_call_id] == message.name
        ):
            del pending[message.tool_call_id]
            history.append({
                "type": "function_result", "name": message.name,
                "call_id": message.tool_call_id,
                "result": [{"type": "text", "text": message.content}],
            })
        else:
            raise ValueError("Ungültige Nachrichtenfolge")
    if pending:
        raise ValueError("Werkzeugantwort fehlt")
    return messages[0].content + "\n" + _FORMAT_INSTRUCTIONS, history


# Übersetzt die Anbieterantwort in Werkzeugaufrufe oder eine Endantwort mit Quellenkennungen.
def _model_turn(interaction) -> ModelTurn:
    if (
        not isinstance(interaction, dict)
        or interaction.get("status") not in {"completed", "requires_action"}
        or interaction.get("errors")
    ):
        raise ValueError("Die Modellantwort ist nicht erfolgreich abgeschlossen")
    steps = interaction.get("steps")
    if not isinstance(steps, list):
        raise ValueError("Die Modellschritte fehlen")
    calls = _calls(steps)
    # Diese Schritte werden in der nächsten Runde an Gemini zurückgegeben. Dadurch
    # kann der Anbieter seine eigenen früheren Aufrufe beim Lesen der Ergebnisse wiedererkennen.
    if calls:
        context = _json(steps)
        if len(context) > 256000:
            raise ValueError("Zu große Gemini-Verlaufsdaten")
        return ModelTurn(tool_calls=calls, model_context=context)
    if interaction["status"] != "completed":
        raise ValueError("Werkzeuganforderung ohne Werkzeug")
    outputs = [step for step in steps if step["type"] == "model_output"]
    if len(outputs) != 1:
        raise ValueError("Genau eine Endantwort wird erwartet")
    content = outputs[0].get("content")
    if not isinstance(content, list) or not content or any(
        not isinstance(part, dict) or part.get("type") != "text"
        or not isinstance(part.get("text"), str) for part in content
    ):
        raise ValueError("Die Endantwort enthält keinen gültigen Text")
    raw = "".join(part["text"] for part in content)
    if len(raw) > 64000:
        raise ValueError("Die Endantwort ist zu groß")
    data = _load_json(raw)
    if not isinstance(data, dict) or set(data) != {"answer", "source_ids"}:
        raise ValueError("Ungültiges Endantwortformat")
    answer, source_ids = data["answer"], data["source_ids"]
    if (
        not isinstance(answer, str) or not answer.strip() or len(answer) > 12000
        or not isinstance(source_ids, list) or len(source_ids) > 1000
        or any(not _identifier(identifier) for identifier in source_ids)
        or len(set(source_ids)) != len(source_ids)
    ):
        raise ValueError("Ungültige Endantwort")
    return ModelTurn(answer=answer, source_ids=tuple(source_ids))


class GeminiModel:
    """Stateless Gemini-Adapter; Werkzeuge führt ausschließlich AgentService aus."""

    # Prüft die Gemini-Konfiguration und richtet den Adapter für die späteren HTTP-Anfragen ein.
    def __init__(
        self, *, api_key: str, model: str = DEFAULT_MODEL,
        request_timeout_seconds: float = 20.0,
        transport: httpx.AsyncBaseTransport | None = None,
    ):
        if not isinstance(api_key, str) or not api_key.strip():
            raise ValueError("GEMINI_API_KEY fehlt oder ist leer.")
        if not isinstance(model, str) or not model.strip():
            raise ValueError("GEMINI_MODEL darf nicht leer sein.")
        if (
            isinstance(request_timeout_seconds, bool)
            or not isinstance(request_timeout_seconds, (int, float))
            or not 0 < request_timeout_seconds <= 120
        ):
            raise ValueError("Das Modellzeitlimit muss größer als 0 und höchstens 120 Sekunden sein.")
        self._api_key = api_key
        self._model = model
        self._timeout = float(request_timeout_seconds)
        self._transport = transport

    # Liest Schlüssel und Modellwahl aus der Umgebung und erstellt den Gemini-Adapter.
    @classmethod
    def from_environment(cls):
        return cls(
            api_key=os.environ.get("GEMINI_API_KEY", ""),
            model=os.environ.get("GEMINI_MODEL", DEFAULT_MODEL),
        )

    # Pro Aufruf entsteht genau ein ModelTurn. Ob danach ein Werkzeug oder eine
    # Endantwort folgt, entscheidet AgentService anhand des zurückgegebenen Schritts.
    async def complete(
        self, *, messages: tuple[AgentMessage, ...], tools: tuple[ToolDefinition, ...],
    ) -> ModelTurn:
        try:
            system_instruction, history = _history(messages)
            declarations = [{
                "type": "function", "name": tool.name,
                "description": tool.description, "parameters": tool.parameters,
            } for tool in tools]
            interaction = await asyncio.wait_for(self._request(
                system_instruction=system_instruction, history=history, tools=declarations,
            ), timeout=self._timeout)
            return _model_turn(interaction)
        except Exception as error:
            # Providerfehler, Schlüssel und interne Details gehören nicht in die API-Antwort.
            raise AgentModelError(_PUBLIC_ERROR) from error

    # Sendet einen Modellschritt an Gemini und liest die JSON-Antwort des Anbieters.
    async def _request(self, *, system_instruction, history, tools):
        # Ein POST pro Modellschritt, keine automatischen Wiederholungen/Fortsetzungen.
        async with httpx.AsyncClient(
            transport=self._transport, timeout=self._timeout, follow_redirects=False,
        ) as http:
            response = await http.post(
                _ENDPOINT, headers={"x-goog-api-key": self._api_key},
                json={
                    "model": self._model, "input": history, "tools": tools,
                    "system_instruction": system_instruction,
                    "store": False, "stream": False,
                    "generation_config": {"max_output_tokens": 4096},
                    "response_format": {
                        "type": "text", "mime_type": "application/json",
                        "schema": _ANSWER_SCHEMA,
                    },
                },
            )
            response.raise_for_status()
            return _load_json(response.text)
