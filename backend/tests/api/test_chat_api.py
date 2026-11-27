# Prüft Eingabevalidierung, Quellenformat und HTTP-Fehler des Chat-Endpunkts.

import asyncio
import json

import httpx
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.api.chat import router
from app.services.agent.agent_protocol import (
    AgentDataChangedError,
    AgentLimitError,
    AgentModelError,
    AgentProtocolError,
    AgentResponse,
    AgentSource,
    AgentTimeoutError,
)


PRIVATE_DETAILS = "secret-api-key /private/silvanus.db SELECT recordings"


# Mit einer austauschbaren Factory lässt sich am HTTP-Endpunkt prüfen, welche
# Fragen den Agenten erreichen und welche zuvor bei der Eingabeprüfung scheitern.
def _app(factory):
    application = FastAPI()
    application.state.agent_service_factory = factory
    application.include_router(router)
    return application


# Erstellt eine feste Chatantwort mit Beispieldaten für den Vergleich mit der HTTP-Antwort.
def _answer():
    return AgentResponse(
        answer="BirdNET liefert einen Modellhinweis auf eine Amsel.",
        sources=(
            AgentSource("S1", "recording_list", json.dumps({
                "total": 1, "limit": 20, "offset": 0,
                "returned_count": 1, "has_more": False,
            })),
            AgentSource("S2", "recording", json.dumps({
                "recording_id": "r1", "filename": "Bach – Frühjahr.wav",
                "results_state": "current", "status": "done",
            }, ensure_ascii=False)),
            AgentSource("S3", "detection", json.dumps({
                "recording_id": "r1", "species_name": "Turdus merula_Common Blackbird",
                "confidence": 0.91, "start_seconds": 0.0, "end_seconds": 3.0,
                "results_state": "current",
            })),
        ),
    )


# Prüft, dass Text und Quellen der Dienstantwort unverfälscht beim Client ankommen.
def test_chat_returns_the_answer_and_the_exact_backend_source_snapshots():
    answer = _answer()
    questions = []

    class Service:
        # Liefert die feste Beispielantwort an die getestete Chatroute.
        async def ask(self, question):
            questions.append(question)
            return answer

    with TestClient(_app(lambda: Service())) as client:
        response = client.post("/chat", json={"question": "Welche Hinweise gibt es?"})

    assert response.status_code == 200
    assert response.json() == answer.to_dict()
    assert questions == ["Welche Hinweise gibt es?"]
    assert set(response.json()) == {"answer", "sources"}


# Prüft, dass die Route eine gültige Frage im ursprünglichen Wortlaut weiterreicht.
@pytest.mark.parametrize("question", ["?", "x" * 4000, "  Welche Arten?\n"],
                         ids=["one-character", "maximum-length", "preserve-whitespace"])
def test_valid_questions_are_forwarded_without_rewriting(question):
    seen = []

    class Service:
        # Zeichnet die beim Testdienst angekommene Frage auf und beantwortet sie.
        async def ask(self, value):
            seen.append(value)
            return AgentResponse("Antwort ohne Daten wegen fehlgeschlagener Abfrage.", ())

    with TestClient(_app(lambda: Service())) as client:
        response = client.post("/chat", json={"question": question})

    assert response.status_code == 200
    assert response.json()["sources"] == []
    assert seen == [question]


# Prüft, dass ungültige Eingaben schon vor dem Aufbau des Agenten HTTP 422 ergeben.
@pytest.mark.parametrize("payload", [
    {},
    {"question": ""},
    {"question": " \n\t"},
    {"question": "x" * 4001},
    {"question": 123},
    {"question": True},
    {"question": None},
    {"question": []},
    {"question": "Bestand?", "model": "another-model"},
    ["Bestand?"],
], ids=["missing", "empty", "blank", "too-long", "number", "boolean",
        "null", "list-question", "unknown-field", "list-body"])
def test_invalid_questions_return_422_before_creating_the_agent(payload):
    created = []

    # Macht sichtbar, ob die Route bei ungültigem Inhalt überhaupt den Dienst anfordert.
    def factory():
        created.append(True)
        raise ValueError(PRIVATE_DETAILS)

    with TestClient(_app(factory)) as client:
        response = client.post("/chat", json=payload)

    assert response.status_code == 422
    assert created == []
    assert PRIVATE_DETAILS not in response.text


# Prüft die frühe Zurückweisung eines fehlerhaft aufgebauten JSON-Textes.
def test_malformed_json_returns_422_without_creating_the_agent():
    created = []

    # Erkennt einen unerwarteten Versuch, für unlesbares JSON einen Agenten aufzubauen.
    def factory():
        created.append(True)
        raise AssertionError("Ungültige Anfragen dürfen keinen Agenten erzeugen.")

    with TestClient(_app(factory)) as client:
        response = client.post(
            "/chat", content='{"question":', headers={"Content-Type": "application/json"},
        )

    assert response.status_code == 422
    assert created == []


# Vergleicht HTTP-Status und öffentlich sichtbare Fehlerstruktur mit der Erwartung.
def _assert_public_error(response, status_code, code):
    assert response.status_code == status_code
    assert set(response.json()) == {"detail"}
    detail = response.json()["detail"]
    assert set(detail) == {"code", "message"}
    assert detail["code"] == code
    assert isinstance(detail["message"], str) and detail["message"].strip()
    assert PRIVATE_DETAILS not in response.text
    assert "secret-api-key" not in response.text
    assert "SELECT" not in response.text


# Prüft den HTTP-Fehler für eine fehlende oder ungültige Chat-Konfiguration.
def test_missing_or_invalid_configuration_returns_a_public_503():
    # Simuliert eine ungültige Konfiguration beim Aufbau des Chatdienstes.
    def factory():
        raise ValueError(PRIVATE_DETAILS)

    with TestClient(_app(factory)) as client:
        response = client.post("/chat", json={"question": "Bestand?"})

    _assert_public_error(response, 503, "chat_not_configured")


# Prüft die Zuordnung der Agentenfehler zu Statuscodes und öffentlichen Meldungen.
@pytest.mark.parametrize("error_class,status_code,code", [
    (AgentTimeoutError, 504, "agent_timeout"),
    (AgentDataChangedError, 409, "data_changed"),
    (AgentModelError, 502, "model_error"),
    (AgentProtocolError, 502, "invalid_model_response"),
    (AgentLimitError, 502, "agent_limit"),
    (RuntimeError, 500, "chat_failed"),
], ids=["timeout", "changed-data", "model", "protocol", "limit", "unexpected"])
def test_agent_errors_have_fixed_public_status_codes_and_messages(error_class, status_code, code):
    class Service:
        # Löst für die eingehende Frage den jeweils untersuchten Agentenfehler aus.
        async def ask(self, question):
            raise error_class(PRIVATE_DETAILS)

    with TestClient(_app(lambda: Service())) as client:
        first = client.post("/chat", json={"question": "Bestand?"})
        second = client.post("/chat", json={"question": "Andere Frage?"})

    _assert_public_error(first, status_code, code)
    assert second.status_code == first.status_code
    assert second.json() == first.json()


# Prüft, dass ein unerwarteter Fehler beim Aufbau des Dienstes keine internen Details verrät.
def test_unexpected_factory_failure_is_reported_without_internal_details():
    # Simuliert einen internen Fehler bei der Erzeugung des Agenten.
    def factory():
        raise RuntimeError(PRIVATE_DETAILS)

    with TestClient(_app(factory)) as client:
        response = client.post("/chat", json={"question": "Bestand?"})

    _assert_public_error(response, 500, "chat_failed")


# Prüft, dass ein Abbruch der Bearbeitung durch die Chatroute weitergereicht wird.
def test_caller_cancellation_propagates_through_the_chat_endpoint():
    class Service:
        # Simuliert den Abbruch der laufenden Modellantwort.
        async def ask(self, question):
            raise asyncio.CancelledError()

    # Sendet die Frage asynchron und beobachtet den Abbruch am HTTP-Client.
    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=_app(lambda: Service())),
            base_url="http://testserver",
        ) as client:
            with pytest.raises(asyncio.CancelledError):
                await client.post("/chat", json={"question": "Bestand?"})

    asyncio.run(scenario())


# Prüft, dass die API-Beschreibung Anfrageformat und unterstützte Quellenarten aufführt.
def test_openapi_describes_the_chat_request_and_known_source_kinds():
    with TestClient(_app(lambda: None)) as client:
        response = client.get("/openapi.json")

    assert response.status_code == 200
    document = response.json()
    operation = document["paths"]["/chat"]["post"]
    assert "200" in operation["responses"]
    assert "422" in operation["responses"]
    schemas = document["components"]["schemas"].values()
    question_schemas = [schema for schema in schemas if "question" in schema.get("properties", {})]
    assert len(question_schemas) == 1
    question = question_schemas[0]
    assert question["required"] == ["question"]
    assert question.get("additionalProperties") is False
    assert question["properties"]["question"]["maxLength"] == 4000
    assert any(set(schema.get("properties", {}).get("kind", {}).get("enum", [])) == {
        "recording_list", "recording", "detection",
    } for schema in schemas)
