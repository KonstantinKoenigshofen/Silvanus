# Prüft das strukturierte Gemini-Antwortschema und die lokalen Grenzen für
# Antwortfelder.

import asyncio
import json

import httpx
import pytest

from app.services.agent.agent_protocol import AgentMessage, AgentModelError
from app.services.agent.agent_tool_session import TOOL_DEFINITIONS
from app.services.agent.gemini_model import GeminiModel


MESSAGES = (
    AgentMessage("system", "Prüfe gespeicherte Daten und Quellen."),
    AgentMessage("user", "Welche Aufnahmen sind gespeichert?"),
)


# Erzeugt eine Anbieterantwort mit vorgegebenem Text und Quellenkennungen.
def _response(answer, source_ids):
    return httpx.Response(200, json={
        "status": "completed",
        "steps": [{
            "type": "model_output",
            "content": [{
                "type": "text",
                "text": json.dumps(
                    {"answer": answer, "source_ids": source_ids},
                    ensure_ascii=False,
                ),
            }],
        }],
    })


# Lässt den Adapter einen Modellschritt über den simulierten HTTP-Dienst ausführen.
def _complete(handler):
    model = GeminiModel(
        api_key="not-a-real-api-key",
        transport=httpx.MockTransport(handler),
    )
    return asyncio.run(model.complete(messages=MESSAGES, tools=TOOL_DEFINITIONS))


# Sammelt die Feldnamen eines verschachtelten Schemas für die Strukturprüfung.
def _schema_keys(value):
    if isinstance(value, dict):
        for key, child in value.items():
            yield key
            yield from _schema_keys(child)
    elif isinstance(value, list):
        for child in value:
            yield from _schema_keys(child)


# Die Struktur der Antwort wird an Gemini geschickt. Längengrenzen prüft der
# Adapter beim Empfang, weshalb sie im Test separat am Backend überprüft werden.
def test_provider_answer_schema_keeps_structure_without_size_constraints():
    requests = []

    # Erfasst das gesendete Antwortschema und liefert die vorbereitete Anbieterantwort.
    def handler(request):
        requests.append(request)
        return _response("Der Bestand ist leer.", [])

    _complete(handler)

    assert len(requests) == 1
    body = json.loads(requests[0].content)
    assert body["response_format"]["mime_type"] == "application/json"
    schema = body["response_format"]["schema"]
    assert schema["type"] == "object"
    assert set(schema["properties"]) == {"answer", "source_ids"}
    assert set(schema["required"]) == {"answer", "source_ids"}
    assert schema["additionalProperties"] is False
    assert schema["properties"]["answer"]["type"] == "string"
    assert schema["properties"]["source_ids"]["type"] == "array"
    assert schema["properties"]["source_ids"]["items"]["type"] == "string"
    assert {"minLength", "maxLength", "maxItems"}.isdisjoint(_schema_keys(schema))


# Prüft die Annahme von Antwortdaten genau an den lokalen Größenobergrenzen.
@pytest.mark.parametrize("answer,source_ids", [
    pytest.param("🌳" * 12000, [], id="answer-12000-codepoints"),
    pytest.param("Antwort.", [f"S{number}" for number in range(1000)], id="sources-1000"),
    pytest.param("Antwort.", ["🌳" * 200], id="source-id-200-codepoints"),
])
def test_local_validation_accepts_exact_limits(answer, source_ids):
    turn = _complete(lambda request: _response(answer, source_ids))

    assert turn.answer == answer
    assert turn.source_ids == tuple(source_ids)


# Prüft, dass überlange Texte oder Quellenlisten bei der lokalen Validierung scheitern.
@pytest.mark.parametrize("answer,source_ids", [
    pytest.param("🌳" * 12001, [], id="answer-12001-codepoints"),
    pytest.param("Antwort.", [f"S{number}" for number in range(1001)], id="sources-1001"),
    pytest.param("Antwort.", ["🌳" * 201], id="source-id-201-codepoints"),
])
def test_local_validation_rejects_exceeded_limits(answer, source_ids):
    with pytest.raises(AgentModelError):
        _complete(lambda request: _response(answer, source_ids))
