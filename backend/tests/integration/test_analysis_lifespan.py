# Prüft, ob FastAPI die Analysewarteschlange beim Start aktiviert und beim Beenden
# stoppt.


from unittest.mock import Mock

from fastapi.testclient import TestClient

from app import main


# Der Kontext des Testclients entspricht dem Starten und Herunterfahren des Servers.
# An diesen Grenzen muss lifespan die Queue starten und wieder anhalten.
def test_lifespan_starts_and_stops_analysis_queue(monkeypatch):
    # Arrange
    fake_queue = Mock()

    # Eine einfache Factory simulieren:
    # Sie liefert unsere Test-Queue statt echter BirdNET-Komponenten.
    monkeypatch.setattr(
        main,
        "create_analysis_queue",
        lambda: fake_queue,
        raising=False,
    )

    # Act: TestClient als Kontextmanager startet
    # und beendet den FastAPI-Lifespan.
    with TestClient(main.app) as client:

        # Assert 1: Queue wurde beim Start gestartet
        fake_queue.start.assert_called_once_with()

        # Assert 2: FastAPI stellt sie den Endpunkten bereit
        assert main.app.state.analysis_queue is fake_queue

        # Assert 3: Backend bleibt erreichbar
        response = client.get("/health")
        assert response.status_code == 200

    # Assert 4: Queue wurde beim Herunterfahren gestoppt
    fake_queue.stop.assert_called_once_with()

    # Assert 5: Referenz wurde freigegeben
    assert main.app.state.analysis_queue is None
