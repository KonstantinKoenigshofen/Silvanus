
import io
import wave
import pytest

from fastapi.testclient import TestClient
from app.main import app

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
        (0, 201),   # Genau am Limit
        (-1, 413),  # Ein Byte über dem Limit
    ],
)
def test_upload_size_boundary(
    tmp_path, monkeypatch, offset, expected_status
):
    wav_content = create_test_wav()

    monkeypatch.setattr(
        "app.main.UPLOAD_DIR",
        tmp_path,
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

    saved_files = list(tmp_path.iterdir())

    if expected_status == 201:
        assert len(saved_files) == 1
        assert saved_files[0].read_bytes() == wav_content
    else:
        assert saved_files == []
