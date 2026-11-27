# Prüft den Gemini-Adapter anhand simulierter HTTP-Antworten und mehrstufiger
# Werkzeugaufrufe.

import asyncio
import json
from contextlib import suppress

import httpx
import pytest

from app.services.agent.agent_protocol import AgentMessage, AgentModelError, AgentProtocolError, ToolCall
from app.services.agent.agent_service import AgentService
from app.services.agent.agent_tool_session import TOOL_DEFINITIONS
from app.services.agent.gemini_model import GeminiModel


KEY = "not-a-real-api-key"
MESSAGES = (AgentMessage("system", "Prüfe Quellen."), AgentMessage("user", "Welche Daten gibt es?"))


# Baut einen simulierten Gemini-Funktionsaufruf mit Name, Kennung und Argumenten.
def _call(call_id="call-1", name="list_recordings", arguments=None):
    return {
        "type": "function_call", "id": call_id, "name": name,
        "arguments": {} if arguments is None else arguments,
    }


# Erstellt den Textausgabeschritt einer simulierten Gemini-Antwort.
def _output(raw=None):
    return {
        "type": "model_output",
        "content": [{"type": "text", "text": raw if raw is not None else json.dumps({
            "answer": "Der Bestand ist leer.", "source_ids": ["S1"],
        })}],
    }


# Verpackt Modellschritte und Bearbeitungsstatus in die simulierte HTTP-Antwort.
def _response(steps=None, *, status="completed", **extra):
    return httpx.Response(200, json={
        "id": "interaction-test", "status": status,
        "steps": [_output()] if steps is None else steps, **extra,
    })


# Erzeugt den Gemini-Adapter mit einem für den Test steuerbaren HTTP-Transport.
def _model(handler, **options):
    return GeminiModel(api_key=KEY, transport=httpx.MockTransport(handler), **options)


# Führt einen Modellschritt mit dem angegebenen Gesprächsverlauf aus.
def _complete(model, messages=MESSAGES):
    return asyncio.run(model.complete(messages=messages, tools=TOOL_DEFINITIONS))


# Bietet für Gemini-Tests einen leeren Aufnahmebestand als Werkzeugantwort an.
class _EmptyReads:
    # Liefert eine leere Aufnahmenübersicht für den simulierten Werkzeugaufruf.
    def list_recordings(self, *, limit=20, offset=0):
        return {
            "recordings": [], "total": 0, "limit": limit,
            "offset": offset, "has_more": False,
        }


# Der Test fängt den ausgehenden HTTP-Aufruf an Gemini ab. So kann er die
# gesendeten Daten und die Übersetzung der Antwort ohne Anbieterzugang prüfen.
def test_http_request_uses_backend_configuration_and_structured_answer():
    requests = []

    # Erfasst die gesendete Gemini-Anfrage und beantwortet sie mit einer strukturierten
    # Testantwort.
    def handler(request):
        requests.append(request)
        return _response()

    result = _complete(_model(handler))

    assert result.answer == "Der Bestand ist leer."
    assert result.source_ids == ("S1",)
    assert result.tool_calls == ()
    assert len(requests) == 1
    request = requests[0]
    assert request.url.scheme == "https"
    assert request.url.host == "generativelanguage.googleapis.com"
    assert request.url.path == "/v1beta/interactions"
    assert KEY not in str(request.url)
    assert request.headers["x-goog-api-key"] == KEY
    body = json.loads(request.content)
    assert body["model"] == "gemini-3.5-flash-lite"
    assert body["store"] is False
    assert body.get("stream", False) is False
    assert "previous_interaction_id" not in body
    assert body["system_instruction"].startswith("Prüfe Quellen.")
    assert body["input"] == [{
        "type": "user_input", "content": [{"type": "text", "text": MESSAGES[1].content}],
    }]
    assert body["generation_config"]["max_output_tokens"] == 4096
    assert body["response_format"]["mime_type"] == "application/json"
    schema = body["response_format"]["schema"]
    assert set(schema["required"]) == {"answer", "source_ids"}
    declarations = {tool["name"]: tool for tool in body["tools"]}
    assert set(declarations) == {"list_recordings", "get_recording_results"}
    for tool in TOOL_DEFINITIONS:
        assert declarations[tool.name]["type"] == "function"
        assert declarations[tool.name]["parameters"] == tool.parameters


# Prüft, dass Gemini-Schritte und mehrere Werkzeugergebnisse vollständig die nächste Anfrage
# erreichen.
def test_all_native_steps_and_parallel_call_results_survive_the_next_http_request():
    steps = [
        {
            "type": "thought", "signature": "c2lnbmF0dXJl",
            "future_signature_metadata": {"algorithm": "opaque-v2"},
        },
        _output("Ich prüfe zuerst die gespeicherten Daten."),
        _call("a", arguments={"limit": 1}),
        _call("b", "get_recording_results", {"recording_id": "r-ä", "min_confidence": 0.7}),
    ]
    steps[-1]["future_call_metadata"] = {"provider_version": 2}
    bodies = []

    # Merkt sich die Anfrageinhalte und simuliert die beiden aufeinanderfolgenden
    # Anbieterantworten.
    def handler(request):
        bodies.append(json.loads(request.content))
        return _response(steps, status="requires_action") if len(bodies) == 1 else _response()

    # Führt die Modellrunde mit den Werkzeugaufrufen und anschließend die Runde mit Ergebnissen
    # aus.
    async def scenario():
        model = _model(handler)
        first = await model.complete(messages=MESSAGES, tools=TOOL_DEFINITIONS)
        assert first.answer is None
        assert [(call.call_id, call.name) for call in first.tool_calls] == [
            ("a", "list_recordings"), ("b", "get_recording_results"),
        ]
        assert json.loads(first.tool_calls[1].arguments_json) == steps[-1]["arguments"]
        assert json.loads(first.model_context) == steps
        history = MESSAGES + (
            AgentMessage("assistant", tool_calls=first.tool_calls, model_context=first.model_context),
            AgentMessage("tool", '{"ok":true,"data":{"source_id":"S1"}}', tool_call_id="a", name="list_recordings"),
            AgentMessage("tool", '{"ok":false,"error":{"code":"recording_not_found"}}', tool_call_id="b", name="get_recording_results"),
        )
        final = await model.complete(messages=history, tools=TOOL_DEFINITIONS)
        assert final.source_ids == ("S1",)

    asyncio.run(scenario())
    assert bodies[1]["input"][1:5] == steps
    assert bodies[1]["input"][-2:] == [
        {"type": "function_result", "call_id": "a", "name": "list_recordings", "result": [
            {"type": "text", "text": '{"ok":true,"data":{"source_id":"S1"}}'},
        ]},
        {"type": "function_result", "call_id": "b", "name": "get_recording_results", "result": [
            {"type": "text", "text": '{"ok":false,"error":{"code":"recording_not_found"}}'},
        ]},
    ]
    assert bodies[1]["tools"] == bodies[0]["tools"]


# Prüft am Zusammenspiel von Adapter und Agent, dass eine echte Werkzeugquelle beim Client
# ankommt.
def test_adapter_and_service_return_a_backend_source_after_an_http_tool_cycle():
    bodies = []

    # Fordert zuerst die Übersicht an und zitiert anschließend die gelieferte Quellenkennung.
    def handler(request):
        body = json.loads(request.content)
        bodies.append(body)
        if len(bodies) == 1:
            return _response([_call()], status="requires_action")
        result = next(step for step in body["input"] if step["type"] == "function_result")
        data = json.loads(result["result"][0]["text"])["data"]
        assert data["total"] == 0
        return _response([_output(json.dumps({
            "answer": "Der Bestand ist leer.", "source_ids": [data["source_id"]],
        }))])

    response = asyncio.run(AgentService(model=_model(handler), read_tools=_EmptyReads()).ask("Bestand?"))

    assert len(bodies) == 2
    assert response.answer == "Der Bestand ist leer."
    assert len(response.sources) == 1
    assert response.sources[0].kind == "recording_list"
    assert response.sources[0].data["total"] == 0
    assert set(response.to_dict()) == {"answer", "sources"}


# Prüft die Trennung zweier paralleler Gesprächsverläufe im selben Modelladapter.
def test_two_questions_use_independent_native_histories_with_the_same_adapter():
    # Koordiniert die beiden Fragen, damit ihre Modellschritte zeitlich überlappen.
    async def scenario():
        started = 0
        both_ready = asyncio.Event()

        # Liefert Antworten für die jeweilige Frage und wartet auf die parallel gestartete
        # Anfrage.
        async def handler(request):
            nonlocal started
            history = json.loads(request.content)["input"]
            question = history[0]["content"][0]["text"]
            results = [step for step in history if step["type"] == "function_result"]
            if not results:
                started += 1
                if started == 2:
                    both_ready.set()
                await both_ready.wait()
                return _response([
                    _output(question), _call("same-call"),
                ], status="requires_action")
            assert history[1]["content"][0]["text"] == question
            source_id = json.loads(results[0]["result"][0]["text"])["data"]["source_id"]
            return _response([_output(json.dumps({"answer": question, "source_ids": [source_id]}))])

        service = AgentService(model=_model(handler), read_tools=_EmptyReads())
        answers = await asyncio.gather(service.ask("Frage A"), service.ask("Frage B"))
        assert [answer.answer for answer in answers] == ["Frage A", "Frage B"]
        assert [answer.sources[0].source_id for answer in answers] == ["S1", "S1"]

    asyncio.run(scenario())


# Prüft, dass der Adapter unbekannte Werkzeugnamen zur Prüfung an den Agentendienst weitergibt.
def test_unknown_tool_name_is_left_for_the_existing_service_allowlist():
    result = _complete(_model(lambda request: _response([
        _call(name="delete_recording"),
    ], status="requires_action")))
    assert result.tool_calls[0].name == "delete_recording"


# Prüft die Zurückweisung einer von Gemini erfundenen Quellenkennung.
def test_service_still_rejects_invented_source_identifiers_from_gemini():
    count = 0

    # Simuliert die Modellrunden bis zur Endantwort mit der unbekannten Kennung.
    def handler(request):
        nonlocal count
        count += 1
        return _response([_call()], status="requires_action") if count == 1 else _response([
            _output('{"answer":"Bestand leer.","source_ids":["invented"]}'),
        ])

    with pytest.raises(AgentProtocolError):
        asyncio.run(AgentService(model=_model(handler), read_tools=_EmptyReads()).ask("Bestand?"))
    assert count == 2


# Prüft, dass Anbieterfehler ohne erneuten Versuch und ohne Weitergabe sensibler Details
# ankommen.
@pytest.mark.parametrize("status_code", [429, 503])
def test_provider_errors_do_not_retry_or_expose_the_key_and_provider_details(status_code):
    count = 0

    # Liefert eine fehlgeschlagene Anbieterantwort und zählt die gesendeten Anfragen.
    def handler(request):
        nonlocal count
        count += 1
        return httpx.Response(status_code, json={
            "error": {"code": status_code, "message": KEY + " private provider details"},
        })

    with pytest.raises(AgentModelError) as error:
        _complete(_model(handler))
    assert count == 1
    assert KEY not in str(error.value)
    assert "private provider details" not in str(error.value)


# Prüft die öffentliche Rückmeldung für eine fehlgeschlagene Netzwerkverbindung.
def test_network_failure_has_a_generic_public_message():
    # Simuliert den Verbindungsfehler beim Aufruf des Anbieters.
    def handler(request):
        raise httpx.ConnectError(KEY + " private transport details", request=request)

    with pytest.raises(AgentModelError) as error:
        _complete(_model(handler))
    assert KEY not in str(error.value)
    assert "private transport details" not in str(error.value)


# Prüft, dass das Zeitlimit des Adapters auch den offenen HTTP-Aufruf abbricht.
def test_adapter_deadline_cancels_an_unfinished_async_request():
    # Startet die Anfrage mit kurzer Frist und beobachtet den Abbruch beim simulierten Anbieter.
    async def scenario():
        cancelled = asyncio.Event()

        # Hält die Anbieterantwort offen und macht den Abbruch der Anfrage beobachtbar.
        async def handler(request):
            try:
                await asyncio.Event().wait()
            finally:
                cancelled.set()

        model = _model(handler, request_timeout_seconds=0.02)
        with pytest.raises(AgentModelError):
            await model.complete(messages=MESSAGES, tools=TOOL_DEFINITIONS)
        assert cancelled.is_set()

    asyncio.run(scenario())


# Prüft, dass der Abbruch durch den Aufrufer auch die asynchrone HTTP-Anfrage beendet.
def test_caller_cancellation_propagates_and_cancels_the_http_request():
    # Bricht die gestartete Modellanfrage gezielt ab, sobald der HTTP-Aufruf läuft.
    async def scenario():
        entered = asyncio.Event()
        cancelled = asyncio.Event()

        # Wartet als simulierter Anbieter auf das Abbruchsignal der laufenden Anfrage.
        async def handler(request):
            entered.set()
            try:
                await asyncio.Event().wait()
            finally:
                cancelled.set()

        task = asyncio.create_task(_model(handler).complete(messages=MESSAGES, tools=TOOL_DEFINITIONS))
        try:
            await asyncio.wait_for(entered.wait(), timeout=2)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            assert cancelled.is_set()
        finally:
            task.cancel()
            with suppress(asyncio.CancelledError):
                await task

    asyncio.run(scenario())


# Prüft, dass offene oder gescheiterte Interaktionen keine fertige Antwort erzeugen.
@pytest.mark.parametrize("status", ["failed", "incomplete", "budget_exceeded", "queued", "in_progress", "cancelled"])
def test_unfinished_or_failed_interactions_never_become_an_answer(status):
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: _response(status=status)))


# Prüft, dass die Aufforderung zur Fortsetzung allein keine zweite HTTP-Anfrage auslöst.
def test_requires_continuation_does_not_trigger_an_automatic_second_request():
    count = 0

    # Zählt Anfragen und liefert den Anbieterstatus, der eine Fortsetzung verlangt.
    def handler(request):
        nonlocal count
        count += 1
        return _response(status="requires_continuation", continuation_token="opaque-next-step")

    with pytest.raises(AgentModelError):
        _complete(_model(handler))
    assert count == 1


# Prüft, dass ein als fehlerhaft markierter Ausgabeschritt nicht als Endantwort gilt.
def test_model_output_error_does_not_become_a_successful_answer():
    output = _output()
    output["error"] = {"code": 13, "message": "private output diagnostic"}
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: _response([output])))


# Prüft die Ablehnung mehrerer konkurrierender Endantworten derselben Interaktion.
def test_multiple_final_model_outputs_are_rejected_instead_of_silently_choosing_one():
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: _response([
            _output('{"answer":"first answer","source_ids":["S1"]}'),
            _output('{"answer":"second answer","source_ids":["S1"]}'),
        ])))


# Prüft, dass Anbieterdiagnosen nicht als erfolgreiche Modellantwort übernommen werden.
def test_interaction_diagnostics_are_not_accepted_as_a_successful_answer():
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: _response(errors=[{
            "code": "backend_error", "message": "private diagnostic",
        }])))


# Prüft die vollständige Ablehnung einer fehlerhaften JSON-Endantwort.
@pytest.mark.parametrize("raw", [
    "not JSON",
    '{"answer":"text","source_ids":[],"extra":true}',
    '{"answer":"a","answer":"b","source_ids":[]}',
    '{"answer":" ","source_ids":[]}',
    '{"answer":"text","source_ids":"S1"}',
    '{"answer":"text","source_ids":[1]}',
    '{"answer":"text","source_ids":["S1","S1"]}',
    json.dumps({"answer": "x" * 12001, "source_ids": []}),
], ids=[
    "not-json", "extra-key", "duplicate-key", "blank-answer",
    "source-string", "source-number", "duplicate-source", "answer-too-long",
])
def test_malformed_final_json_is_rejected_without_a_partial_answer(raw):
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: _response([_output(raw)])))


# Prüft die Ablehnung leerer oder fehlerhaft aufgebauter Modellschritte.
@pytest.mark.parametrize("steps", [
    [],
    [{"type": "thought", "signature": "c2ln"}],
    [_call(call_id=" ")],
    [_call(name="")],
    [{"type": "function_call", "id": "c1", "name": "list_recordings", "arguments": []}],
])
def test_empty_or_invalid_model_steps_are_rejected(steps):
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: _response(steps)))


# Prüft, dass bei fehlendem Anbieter-Verlauf keine Folgeanfrage gesendet wird.
def test_missing_native_context_is_rejected_before_sending_a_followup_request():
    requests = []
    history = MESSAGES + (
        AgentMessage("assistant", tool_calls=(ToolCall("c1", "list_recordings", "{}"),)),
        AgentMessage("tool", '{"ok":true}', tool_call_id="c1", name="list_recordings"),
    )
    with pytest.raises(AgentModelError):
        _complete(_model(lambda request: requests.append(request) or _response()), history)
    assert requests == []


# Prüft die Konfiguration, bevor der Adapter eine Verbindung zum Anbieter aufbauen kann.
@pytest.mark.parametrize("options", [
    {"api_key": " "},
    {"model": ""},
    {"request_timeout_seconds": True},
    {"request_timeout_seconds": 0},
    {"request_timeout_seconds": float("nan")},
    {"request_timeout_seconds": 121},
])
def test_invalid_configuration_is_rejected_before_a_request(options):
    with pytest.raises(ValueError):
        GeminiModel(**{"api_key": KEY, **options})


# Prüft Schlüsselpflicht und Modellwahl bei der Konfiguration über Umgebungsvariablen.
def test_environment_configuration_requires_a_key_and_honours_explicit_model(monkeypatch):
    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    with pytest.raises(ValueError):
        GeminiModel.from_environment()
    monkeypatch.setenv("GEMINI_API_KEY", KEY)
    monkeypatch.setenv("GEMINI_MODEL", "gemini-3.8-flash")
    settings = {}

    # Erfasst die Modellwahl des aus der Umgebung konfigurierten Adapters.
    def capture(self, **kwargs):
        settings.update(kwargs)

    monkeypatch.setattr(GeminiModel, "__init__", capture)
    model = GeminiModel.from_environment()
    assert isinstance(model, GeminiModel)
    assert settings["api_key"] == KEY
    assert settings["model"] == "gemini-3.8-flash"

