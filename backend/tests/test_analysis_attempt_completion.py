
from app.repositories.recording_repository import (
    create_recording,
    claim_recording_for_analysis,
    get_recording,
    finish_recording_analysis,
)

from app.repositories.analysis_repository import (
    complete_recording_analysis,
)


def test_successful_analysis_saves_attempt_id(tmp_path):
    # Arrange: Aufnahme in SQLite anlegen
    db_path = tmp_path / "test.sqlite"

    create_recording(
        db_path=db_path,
        recording_id="recording-123",
        filename="forest.wav",
        file_path=tmp_path / "forest.wav",
    )

    # Analyse übernehmen: uploaded -> processing
    claimed = claim_recording_for_analysis(
        db_path=db_path,
        recording_id="recording-123",
    )

    assert claimed is True

    # Act: Analyse erfolgreich abschließen
    saved_count = complete_recording_analysis(
        db_path=db_path,
        recording_id="recording-123",
        detections=[],
        analysis_attempt_id="attempt-2",
    )

    # Assert: Abschluss wurde gespeichert
    assert saved_count == 0

    recording = get_recording(
        db_path=db_path,
        recording_id="recording-123",
    )

    assert recording is not None
    assert recording["status"] == "done"

    # NEU: Genau dieser Analyseversuch
    # wurde als abgeschlossen gespeichert.
    assert (
        recording["last_completed_analysis_attempt_id"]
        == "attempt-2"
    )


def test_failed_analysis_saves_attempt_id(tmp_path):
    # Arrange: Eine neue Aufnahme anlegen
    db_path = tmp_path / "failed_analysis.sqlite"

    create_recording(
        db_path=db_path,
        recording_id="recording-456",
        filename="forest.wav",
        file_path=tmp_path / "forest.wav",
    )

    # Analyse übernehmen: uploaded -> processing
    claimed = claim_recording_for_analysis(
        db_path=db_path,
        recording_id="recording-456",
    )

    assert claimed is True

    # Act: Analyse schlägt fehl
    finished = finish_recording_analysis(
        db_path=db_path,
        recording_id="recording-456",
        final_status="failed",
        analysis_attempt_id="attempt-3",
    )

    # Assert 1: Fehlerstatus wurde gespeichert
    assert finished is True

    recording = get_recording(
        db_path=db_path,
        recording_id="recording-456",
    )

    assert recording is not None
    assert recording["status"] == "failed"

    # Assert 2: Auch der fehlgeschlagene
    # Analyseversuch gilt als abgeschlossen.
    assert (
        recording["last_completed_analysis_attempt_id"]
        == "attempt-3"
    )

    # Assert 3: Es gibt keinen erfolgreichen
    # Analysezeitpunkt.
    assert recording["last_successful_analysis_at"] is None
