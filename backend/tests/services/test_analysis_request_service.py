from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from unittest.mock import Mock
from uuid import UUID

import pytest

from app.repositories.analysis_job_repository import (
    claim_queued_analysis,
    fail_recording_analysis,
    request_recording_analysis,
)
from app.repositories.recording_repository import create_recording, get_recording
from app.repositories.schema_migrations import migrate_database
from app.services.recordings.analysis_request_service import (
    AnalysisQueueUnavailable,
    AnalysisRequestConflict,
    request_analysis,
)


@pytest.fixture
def db_path(tmp_path):
    path = tmp_path / "analysis.db"
    migrate_database(path)
    create_recording(path, "one", "one.wav", tmp_path / "one.wav")
    return path


@pytest.mark.parametrize("reanalyze", [False, True])
def test_request_saves_attempt_before_submitting_to_queue(db_path, reanalyze):
    if reanalyze:
        assert request_recording_analysis(db_path, "one", "failed-attempt") == "uploaded"
        assert claim_queued_analysis(db_path, "one", "failed-attempt")
        assert fail_recording_analysis(db_path, "one", "failed-attempt")

    def accept(recording_id, *, analysis_attempt_id):
        recording = get_recording(db_path, recording_id)
        assert recording["status"] == "queued"
        assert recording["current_analysis_attempt_id"] == analysis_attempt_id
        assert recording["analysis_queued_at"] is not None
        return True

    queue = Mock()
    queue.submit.side_effect = accept

    attempt_id = request_analysis(db_path, queue, "one", reanalyze=reanalyze)

    assert str(UUID(attempt_id)) == attempt_id
    queue.submit.assert_called_once_with("one", analysis_attempt_id=attempt_id)


def test_concurrent_requests_submit_only_one_attempt(db_path):
    callers_ready = Barrier(2)
    queue = Mock()
    queue.submit.return_value = True

    def request():
        callers_ready.wait(timeout=5)
        return request_analysis(db_path, queue, "one")

    with ThreadPoolExecutor(max_workers=2) as executor:
        requests = [executor.submit(request) for _ in range(2)]

    failures = [future.exception() for future in requests if future.exception() is not None]
    accepted = [future.result() for future in requests if future.exception() is None]
    assert len(failures) == len(accepted) == 1
    assert isinstance(failures[0], AnalysisRequestConflict)
    assert get_recording(db_path, "one")["current_analysis_attempt_id"] == accepted[0]
    queue.submit.assert_called_once_with("one", analysis_attempt_id=accepted[0])


@pytest.mark.parametrize("stopped", [False, True])
def test_failed_submission_restores_waiting_attempt(db_path, stopped):
    before = get_recording(db_path, "one")
    queue = Mock()
    if stopped:
        queue.submit.side_effect = RuntimeError("Queue stopped")
        expected_error = AnalysisQueueUnavailable
    else:
        queue.submit.return_value = False
        expected_error = AnalysisRequestConflict

    with pytest.raises(expected_error):
        request_analysis(db_path, queue, "one")

    queue.submit.assert_called_once()
    assert get_recording(db_path, "one") == before


@pytest.mark.parametrize("replaced", [False, True])
def test_failed_submission_does_not_revert_an_advanced_attempt(db_path, replaced):
    def reject(recording_id, *, analysis_attempt_id):
        assert claim_queued_analysis(db_path, recording_id, analysis_attempt_id)
        if replaced:
            assert fail_recording_analysis(db_path, recording_id, analysis_attempt_id)
            assert request_recording_analysis(
                db_path, recording_id, "new-attempt", reanalyze=True,
            ) == "failed"
        return False

    queue = Mock()
    queue.submit.side_effect = reject
    with pytest.raises(AnalysisRequestConflict, match="Analyseauftrag bereits eingereiht"):
        request_analysis(db_path, queue, "one")

    recording = get_recording(db_path, "one")
    submitted_id = queue.submit.call_args.kwargs["analysis_attempt_id"]
    assert recording["status"] == ("queued" if replaced else "processing")
    assert recording["current_analysis_attempt_id"] == ("new-attempt" if replaced else submitted_id)
