from fastapi.testclient import TestClient

from app import config, main


# Eine unbekannte Aufnahme muss sofort nach dem Start regulär mit 404 beantwortet
# werden können. Das setzt voraus, dass die nötigen Tabellen schon existieren.
def test_detections_returns_404_with_a_fresh_database():
    assert not config.DB_PATH.exists()

    with TestClient(main.app, raise_server_exceptions=False) as client:
        response = client.get(
            "/recordings/missing/detections"
        )

    assert response.status_code == 404