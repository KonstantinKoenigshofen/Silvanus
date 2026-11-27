# Prüft den Chat-Endpunkt mit SQLite-Quellen, Analysevergleichen und optionaler
# Gemini-Konfiguration.

import hashlib
import io
import json
import wave
from unittest.mock import Mock

import httpx
import pytest
from fastapi.testclient import TestClient

from app import config, main
from app.services.agent import agent_factory
from app.services.agent.agent_protocol import AgentResponse
from app.services.agent.gemini_model import GeminiModel
from app.repositories.recording_repository import create_recording
from analysis_examples import TEST_PROVENANCE
from app.services.agent.agent_protocol import ModelTurn, ToolCall
from app.services.agent.agent_read_tools import AgentReadTools
from app.services.agent.agent_service import AgentService
from app.workers.analysis_worker import AnalysisWorker


# Stellt für den Teststart eine kontrollierbare Analysequeue bereit.
def _queue(monkeypatch):
    queue = Mock()
    queue.submit.return_value = True
    monkeypatch.setattr(main, "create_analysis_queue", lambda: queue)
    return queue


# Erzeugt eine gültige WAV-Datei im Speicher für den HTTP-Upload.
def _wav():
    stream = io.BytesIO()
    with wave.open(stream, "wb") as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(16000)
        output.writeframes(b"\0\0" * 160)
    return stream.getvalue()


# Für einen Vergleich zählt die Modellkonfiguration beim jeweiligen Analyselauf.
# Die Frage wird erst später gestellt, wenn beide Ergebnisstände schon gespeichert sind.
def test_chat_compares_old_and_new_success_with_their_original_settings(monkeypatch):
    _queue(monkeypatch)

    class Model:
        # Simuliert die für den Vergleich nötigen Modellschritte und nennt die gelesenen
        # Quellen.
        async def complete(self, *, messages, tools):
            if messages[-1].role == "user":
                return ModelTurn(tool_calls=(ToolCall("list", "list_recordings", "{}"),))
            rows = json.loads(messages[-1].content)["data"]["recordings"]
            return ModelTurn(answer="Beide Aufnahmen wurden ausgewertet.",
                             source_ids=tuple(row["source_id"] for row in rows))

    monkeypatch.setattr(main.app.state, "agent_service_factory", lambda: AgentService(
        model=Model(), read_tools=AgentReadTools(config.DB_PATH)))
    inference = Mock()
    worker = AnalysisWorker(inference, config.DB_PATH)
    with TestClient(main.app) as client:
        # Lädt eine WAV hoch, speichert ein Ergebnis mit den vorgegebenen Modellangaben und
        # liefert den API-Pfad der Aufnahme für den Vergleich.
        def analyze(filename, version, threshold):
            uploaded = client.post("/recordings", files={"file": (filename, _wav(), "audio/wav")}).json()
            inference.analyze_recording.return_value = {
                "detections": [],
                "provenance": {**TEST_PROVENANCE, "model_version": version,
                               "settings": {"default_confidence_threshold": threshold}},
            }
            worker.process_recording(uploaded["id"], analysis_attempt_id=uploaded["analysis_attempt_id"])
            return f"/recordings/{uploaded['id']}"

        old = analyze("mai.wav", "2.4", 0.1)
        original = client.get(f"{old}/detections").json()
        analyze("juni.wav", "2.5", 0.4)
        assert client.post(f"{old}/analyze", json={"reanalyze": True}).status_code == 409
        response = client.post("/chat", json={"question": "Vergleiche Mai und Juni."})
        assert response.status_code == 200
        note = response.json()["comparison_note"]
        for value in ("Modellversion", "2.4", "2.5", "Konfidenzschwelle", "0,1", "0,4"):
            assert value in note
        assert client.get(f"{old}/detections").json() == original


# Prüft, dass Aufnahmeverwaltung und Statuscheck auch ohne konfigurierten Gemini-Schlüssel
# laufen.
def test_backend_without_a_gemini_key_keeps_health_upload_and_recordings_available(monkeypatch):
    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    _queue(monkeypatch)

    with TestClient(main.app) as client:
        assert client.get("/health").json() == {"status": "ok"}
        uploaded = client.post("/recordings", files={"file": ("vogel.wav", _wav(), "audio/wav")})
        assert uploaded.status_code == 201
        assert uploaded.json()["analysis_status"] == "queued"
        assert len(client.get("/recordings").json()) == 1
        unavailable = client.post("/chat", json={"question": "Welche Daten gibt es?"})
        assert unavailable.status_code == 503
        assert unavailable.json()["detail"]["code"] == "chat_not_configured"
        assert client.get("/health").status_code == 200


# Prüft, dass der Chatdienst erst bei einer Frage den aktuell eingestellten Datenbankpfad
# erhält.
def test_chat_factory_is_lazy_and_uses_the_current_database_path(monkeypatch, tmp_path):
    _queue(monkeypatch)
    paths = []

    class Service:
        # Liefert die vorbereitete Antwort des Testdienstes an die Chatroute.
        async def ask(self, question):
            return AgentResponse("Antwort aus der Testumgebung.", ())

    # Zeichnet den beim Aufbau des Chatdienstes verwendeten Datenbankpfad auf.
    def create_service(db_path):
        paths.append(db_path)
        return Service()

    monkeypatch.setattr(main, "create_agent_service", create_service, raising=False)
    changed_path = tmp_path / "changed-after-import.db"

    with TestClient(main.app) as client:
        assert paths == []
        assert client.post("/chat", json={"question": " "}).status_code == 422
        assert paths == []
        monkeypatch.setattr(config, "DB_PATH", changed_path)
        response = client.post("/chat", json={"question": "Frage"})

    assert response.status_code == 200
    assert paths == [changed_path]


# Prüft am HTTP-Endpunkt, dass die Antwort echte SQLite-Quellen zitiert und die Daten
# unverändert bleiben.
def test_real_http_endpoint_reads_sqlite_and_returns_sources_without_changing_the_database(monkeypatch):
    _queue(monkeypatch)
    requests = []
    filename = "Amsel im Wald.wav"

    # Beantwortet die simulierten Gemini-Aufrufe passend zu den übermittelten Werkzeugdaten.
    def handler(request):
        body = json.loads(request.content)
        requests.append(body)
        assert body["store"] is False
        if len(requests) == 1:
            steps = [{"type": "thought", "signature": "opaque-signature"}, {
                "type": "function_call", "id": "read-list", "name": "list_recordings",
                "arguments": {},
            }]
            state = "requires_action"
        else:
            assert body["input"][1]["signature"] == "opaque-signature"
            tool = next(step for step in body["input"] if step["type"] == "function_result")
            data = json.loads(tool["result"][0]["text"])["data"]
            assert data["total"] == 1
            assert data["recordings"][0]["filename"] == filename
            source_id = data["recordings"][0]["source_id"]
            steps = [{"type": "model_output", "content": [{"type": "text", "text": json.dumps({
                "answer": f"Es ist die Aufnahme {filename} gespeichert.", "source_ids": [source_id],
            })}]}]
            state = "completed"
        return httpx.Response(200, json={"status": state, "steps": steps})

    model = GeminiModel(api_key="fake-key", transport=httpx.MockTransport(handler))
    monkeypatch.setattr(agent_factory.GeminiModel, "from_environment", classmethod(lambda cls: model), raising=False)

    with TestClient(main.app) as client:
        create_recording(config.DB_PATH, "r1", filename, config.UPLOAD_DIR / "private-internal.wav")
        before = hashlib.sha256(config.DB_PATH.read_bytes()).hexdigest()
        response = client.post("/chat", json={"question": "Welche Aufnahmen gibt es?"})
        after = hashlib.sha256(config.DB_PATH.read_bytes()).hexdigest()

    assert response.status_code == 200
    assert len(requests) == 2
    assert before == after
    result = response.json()
    assert result["sources"] == [{
        "source_id": "S2", "kind": "recording", "data": {
            "recording_id": "r1", "filename": filename, "status": "uploaded",
            "uploaded_at": result["sources"][0]["data"]["uploaded_at"],
            "last_successful_analysis_at": None, "results_state": "none",
            "analysis_provenance": None, "recorded_at": None, "location": None,
        },
    }]
    assert "private-internal" not in json.dumps(requests)
    assert "private-internal" not in response.text
    assert "model_context" not in response.text


# Prüft Zeitbudget und verzögerten Datenbankzugriff beim Erzeugen des Chatagenten.
def test_factory_uses_the_chat_time_budget_and_construction_does_not_touch_database(monkeypatch, tmp_path):
    database = tmp_path / "must-stay-absent.db"
    settings = {}
    fake_model = object()
    expected_service = object()
    monkeypatch.setattr(agent_factory.GeminiModel, "from_environment", classmethod(lambda cls: fake_model), raising=False)

    # Hält die Argumente fest, mit denen die Factory den Agentendienst zusammenbaut.
    def construct_service(**kwargs):
        settings.update(kwargs)
        return expected_service

    monkeypatch.setattr(agent_factory, "AgentService", construct_service, raising=False)
    service = agent_factory.create_agent_service(database)

    assert service is expected_service
    assert settings["model"] is fake_model
    assert settings["timeout_seconds"] == 90.0
    assert not database.exists()


# Prüft die lokale Fehlermeldung für einen fehlenden Schlüssel oder eine ungültige Modellangabe.
@pytest.mark.parametrize("model", [None, ""])
def test_missing_key_or_invalid_model_produces_a_local_configuration_error(monkeypatch, tmp_path, model):
    if model is None:
        monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    else:
        monkeypatch.setenv("GEMINI_API_KEY", "fake-key")
        monkeypatch.setenv("GEMINI_MODEL", model)
    database = tmp_path / "must-stay-absent.db"

    with pytest.raises(ValueError):
        agent_factory.create_agent_service(database)
    assert not database.exists()
