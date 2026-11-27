# Prüft, wie der Chat-Agent anbieterspezifischen Kontext zwischen Modellschritten
# weitergibt.

import asyncio
import json

import pytest

from app.services.agent.agent_protocol import (
    AgentMessage,
    AgentProtocolError,
    ModelTurn,
    ToolCall,
)
from app.services.agent.agent_service import AgentService


# Zählt Werkzeugaufrufe, ohne für die Modellkontexttests eine Datenbank zu benötigen.
class _Reads:
    # Initialisiert den Zähler für die beobachteten Leseaufrufe des Testwerkzeugs.
    def __init__(self):
        self.calls = 0

    # Liefert eine leere Aufnahmenseite und zählt den Zugriff.
    def list_recordings(self, *, limit=20, offset=0):
        self.calls += 1
        return {
            "recordings": [], "total": 0, "limit": limit,
            "offset": offset, "has_more": False,
        }


# Ein simuliertes Modell gibt internen Verlauf mit. Nur das Modell soll diese
# Daten in der nächsten Runde zurückerhalten, der Chatnutzer sieht die Endantwort.
# Erstellt einen simulierten Werkzeugaufruf mit vorgegebenem Modellkontext und Aufrufkennung.
def _call(context, *, call_id="c1"):
    return ModelTurn(
        tool_calls=(ToolCall(call_id, "list_recordings", "{}"),),
        model_context=context,
    )


# Bildet aus der Kennung der gelesenen leeren Liste eine belegte Modellantwort.
def _answer(messages):
    envelope = json.loads([message for message in messages if message.role == "tool"][-1].content)
    return ModelTurn(answer="Der Bestand ist leer.", source_ids=(envelope["data"]["source_id"],))


# Prüft, dass Modelladapter ohne zusätzlichen Anbieterkontext verwendbar bleiben.
def test_provider_context_is_optional_for_existing_model_implementations():
    assert AgentMessage("user", "Frage").model_context is None
    assert ModelTurn(answer="Antwort").model_context is None


# Prüft, dass interne Verlaufsdaten unverändert an das Modell zurückgehen und intern bleiben.
def test_service_forwards_opaque_context_exactly_without_exposing_it_as_answer_data():
    context = '  [{"type":"thought","signature":"opaque-ä-123"}]\n'
    reads = _Reads()

    class Model:
        # Liefert internen Kontext und untersucht, wie er in der nächsten Modellrunde ankommt.
        async def complete(self, *, messages, tools):
            assistants = [message for message in messages if message.role == "assistant"]
            if not assistants:
                return _call(context)
            assert assistants[0].model_context == context
            assert assistants[0].content == ""
            assert all(message.model_context is None for message in messages if message.role != "assistant")
            return _answer(messages)

    response = asyncio.run(AgentService(model=Model(), read_tools=reads).ask("Welche Daten gibt es?"))

    assert reads.calls == 1
    assert set(response.to_dict()) == {"answer", "sources"}
    assert "opaque" not in json.dumps(response.to_dict())


# Prüft, dass im Verlauf jeder Modellschritt seinen eigenen Kontext behält.
def test_each_model_turn_keeps_its_own_context_in_the_existing_history():
    contexts = ('[{"turn":1}]', '[{"turn":2}]')
    reads = _Reads()

    class Model:
        # Simuliert mehrere aufeinanderfolgende Modellrunden mit unterscheidbaren Verlaufsdaten.
        async def complete(self, *, messages, tools):
            assistants = [message for message in messages if message.role == "assistant"]
            assert [message.model_context for message in assistants] == list(contexts[:len(assistants)])
            if len(assistants) < 2:
                return _call(contexts[len(assistants)], call_id=f"c{len(assistants) + 1}")
            return _answer(messages)

    response = asyncio.run(AgentService(model=Model(), read_tools=reads).ask("Bestand prüfen"))

    assert reads.calls == 2
    assert response.sources[0].kind == "recording_list"


# Prüft die frühzeitige Ablehnung ungültiger Verlaufsdaten vor jedem Werkzeugzugriff.
@pytest.mark.parametrize(
    "context", [b"opaque", {}, [], 0, "", " \n", "x" * 256001],
    ids=["bytes", "dict", "list", "number", "empty", "blank", "too-long"],
)
def test_invalid_provider_context_is_rejected_before_any_tool_is_executed(context):
    reads = _Reads()

    class Model:
        # Liefert den jeweils zu prüfenden unzulässigen Kontext mit einem Werkzeugaufruf.
        async def complete(self, *, messages, tools):
            return _call(context)

    with pytest.raises(AgentProtocolError):
        asyncio.run(AgentService(model=Model(), read_tools=reads).ask("Bestand prüfen"))

    assert reads.calls == 0


# Prüft die Annahme eines gültigen Kontexts genau an der Größenobergrenze.
def test_context_at_the_size_limit_is_preserved_without_provider_specific_parsing():
    context = "x" * 256000
    reads = _Reads()

    class Model:
        # Liefert den Kontext an der Längengrenze und prüft seine Übergabe an die nächste Runde.
        async def complete(self, *, messages, tools):
            assistants = [message for message in messages if message.role == "assistant"]
            if not assistants:
                return _call(context)
            assert assistants[0].model_context == context
            return _answer(messages)

    response = asyncio.run(AgentService(model=Model(), read_tools=reads).ask("Bestand prüfen"))

    assert reads.calls == 1
    assert response.answer == "Der Bestand ist leer."


# Prüft die Trennung der Verläufe gleichzeitiger Fragen trotz identischer Aufrufkennung.
def test_concurrent_questions_share_no_provider_context_even_with_the_same_call_id():
    # Startet die parallelen Fragen und führt ihre Modellrunden kontrolliert zusammen.
    async def scenario():
        first_turns_ready = asyncio.Event()
        reads = _Reads()

        class Model:
            # Richtet den Zustand ein, mit dem das Testmodell die parallelen Fragen koordiniert.
            def __init__(self):
                self.first_turns = 0

            # Liefert je Frage eigene Verlaufsdaten für den ansonsten gleich benannten
            # Werkzeugaufruf.
            async def complete(self, *, messages, tools):
                question = next(message.content for message in messages if message.role == "user")
                context = json.dumps({"question": question})
                assistants = [message for message in messages if message.role == "assistant"]
                if not assistants:
                    self.first_turns += 1
                    if self.first_turns == 2:
                        first_turns_ready.set()
                    await first_turns_ready.wait()
                    return _call(context, call_id="same-id")
                assert len(assistants) == 1
                assert assistants[0].model_context == context
                return _answer(messages)

        model = Model()
        service = AgentService(model=model, read_tools=reads)
        responses = await asyncio.gather(service.ask("Frage A"), service.ask("Frage B"))
        assert model.first_turns == 2
        assert reads.calls == 2
        assert [response.sources[0].source_id for response in responses] == ["S1", "S1"]

    asyncio.run(scenario())
