
import io
import wave
import pytest

from fastapi.testclient import TestClient
from app.main import app
from unittest.mock import Mock

from app import main
from app.workers.analysis_queue import AnalysisQueue


@pytest.fixture(autouse=True)
def available_analysis_queue(monkeypatch):
    queue = Mock(spec=AnalysisQueue)
    queue.submit.return_value = True
    monkeypatch.setattr(main.app.state, "analysis_queue", queue, raising=False)

client = TestClient(app)


def create_test_wav():
    """Erstellt eine kleine gültige WAV-Datei im Speicher."""
    buffer = io.BytesIO()

    with wave.open(buffer, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(16000)
        wav.writeframes(b"\x00\x00" * 1600)

    return buffer.getvalue()



def test_upload_wav_creates_recording(tmp_path, monkeypatch):
    # Temporäres Speicherverzeichnis verwenden
    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path
    )

    response = client.post(
        "/recordings",
        files={
            "file": (
                "forest.wav",
                create_test_wav(),
                "audio/wav",
            )
        },
    )

    assert response.status_code == 201

    data = response.json()

    assert "id" in data
    assert data["status"] == "uploaded"




def test_upload_saves_file(tmp_path, monkeypatch):
    # Arrange: Temporäres Speicherverzeichnis festlegen
    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path,
        raising=False,
    )

    wav_content = create_test_wav()

    # Act: Audiodatei hochladen
    response = client.post(
        "/recordings",
        files={
            "file": (
                "forest.wav",
                wav_content,
                "audio/wav",
            )
        },
    )

    # Assert: Datei wurde korrekt gespeichert
    assert response.status_code == 201

    recording_id = response.json()["id"]
    saved_file = tmp_path / f"{recording_id}.wav"

    assert saved_file.exists()
    assert saved_file.read_bytes() == wav_content


def test_rejects_non_wav_file(tmp_path, monkeypatch):
    # Arrange: Temporäres Speicherverzeichnis
    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path,
    )

    # Act: Textdatei statt Audiodatei hochladen
    response = client.post(
        "/recordings",
        files={
            "file": (
                "notes.txt",
                b"This is not an audio file.",
                "text/plain",
            )
        },
    )

    # Assert: Upload wird abgelehnt
    assert response.status_code == 400

    # Es darf keine Datei gespeichert worden sein
    assert list(tmp_path.iterdir()) == []


def test_rejects_fake_wav_file(tmp_path, monkeypatch):
    # Arrange
    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path
    )

    fake_audio = b"Dies ist keine Audiodatei."

    # Act
    response = client.post(
        "/recordings",
        files={
            "file": (
                "fake.wav",
                fake_audio,
                "audio/wav",
            )
        },
    )

    # Assert
    assert response.status_code == 400

    # Es darf keine Datei gespeichert worden sein
    assert list(tmp_path.iterdir()) == []


def test_rejects_file_exceeding_size_limit(
    tmp_path, monkeypatch
):
    # Arrange: Temporäres Speicherverzeichnis
    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path
    )

    # Limit auf 1024 setzten (wegen weniger BEarbeiungszeit) und eine Datei über dem Limit erstellen
    monkeypatch.setattr(
        "app.main.MAX_UPLOAD_BYTES",
        1024,
        raising=False
    )

    wav_content = create_test_wav()
    assert len(wav_content) > 1024

    # Act: Datei hochladen
    response = client.post(
        "/recordings",
        files={
            "file": (
                "forest.wav",
                wav_content,
                "audio/wav",
            )
        },
    )

    # Assert: Datei muss abgelehnt werden
    assert response.status_code == 413

    # Keine Datei darf zurückbleiben
    assert list(tmp_path.iterdir()) == []




@pytest.mark.parametrize(
    "offset, expected_status",
    [
        (0, 201),
        (-1, 413),
    ],
)
def test_upload_size_boundary(
    tmp_path, monkeypatch, offset, expected_status
):
    wav_content = create_test_wav()

    # Eigenes Verzeichnis für Audiodateien
    upload_dir = tmp_path / "recordings"

    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        upload_dir,
    )

    monkeypatch.setattr(
        "app.main.MAX_UPLOAD_BYTES",
        len(wav_content) + offset,
    )

    response = client.post(
        "/recordings",
        files={
            "file": (
                "forest.wav",
                wav_content,
                "audio/wav",
            )
        },
    )

    assert response.status_code == expected_status

    # Nur gespeicherte Audiodateien überprüfen
    saved_files = list(upload_dir.iterdir())

    if expected_status == 201:
        assert len(saved_files) == 1
        assert saved_files[0].read_bytes() == wav_content
    else:
        assert saved_files == []



def test_get_recording_after_upload():
    # Arrange: Gültige WAV-Datei hochladen
    upload_response = client.post(
        "/recordings",
        files={
            "file": (
                "forest.wav",
                create_test_wav(),
                "audio/wav",
            )
        },
    )

    assert upload_response.status_code == 201

    recording_id = upload_response.json()["id"]

    # Act: Aufnahme über die API abrufen
    response = client.get(
        f"/recordings/{recording_id}"
    )

    # Assert: Gespeicherte Metadaten prüfen
    assert response.status_code == 200

    data = response.json()

    assert data["id"] == recording_id
    assert data["filename"] == "forest.wav"
    assert data["status"] == "queued"
    assert "uploaded_at" in data

    
def test_get_recordings_returns_all_uploads():
    # Arrange: Zwei Aufnahmen hochladen
    recording_ids = []

    for filename in ["forest.wav", "meadow.wav"]:
        response = client.post(
            "/recordings",
            files={
                "file": (
                    filename,
                    create_test_wav(),
                    "audio/wav",
                )
            },
        )

        assert response.status_code == 201
        recording_ids.append(response.json()["id"])

    # Act: Alle Aufnahmen abrufen
    response = client.get("/recordings")

    # Assert
    assert response.status_code == 200

    recordings = response.json()

    assert isinstance(recordings, list)
    assert len(recordings) == 2

    assert {r["id"] for r in recordings} == set(recording_ids)

    assert {r["filename"] for r in recordings} == {
        "forest.wav",
        "meadow.wav",
    }

    assert all(r["status"] == "queued" for r in recordings)

