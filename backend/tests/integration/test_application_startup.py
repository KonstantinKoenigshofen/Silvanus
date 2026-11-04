from fastapi.testclient import TestClient

from app import main


def test_detections_returns_404_with_a_fresh_database():
    assert not main.DB_PATH.exists()

    with TestClient(main.app, raise_server_exceptions=False) as client:
        response = client.get(
            "/recordings/missing/detections"
        )

    assert response.status_code == 404