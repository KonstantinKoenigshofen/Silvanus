# Prüft Zeitgrenzen und Abbruch des laufenden Auftrags beim Herunterfahren.

from threading import Event

import pytest

from app.workers.analysis_queue import AnalysisQueue


# Beim Stoppen zählen zwei Dinge. Der aktive Worker soll zeitlich begrenzt
# anhalten, und ein wartender Auftrag soll für den nächsten Start erhalten bleiben.
def test_shutdown_cancels_current_job_and_never_starts_waiting_jobs():
    entered, cancelled = Event(), Event()
    processed = []
    closed = []

    class Worker:
        # Blockiert den ersten Auftrag bis zum Abbruch und vermerkt, welche Aufnahmen gestartet
        # wurden.
        def process_recording(self, recording_id, **kwargs):
            processed.append(recording_id)
            entered.set()
            assert cancelled.wait(5)

    queue = AnalysisQueue(
        Worker(), cancel=cancelled.set, close=lambda: closed.append(True),
        shutdown_grace_seconds=0.05, shutdown_timeout_seconds=1,
    )
    queue.start()
    try:
        queue.submit("running", analysis_attempt_id="a1")
        assert entered.wait(2)
        queue.submit("waiting", analysis_attempt_id="a2")
        queue.stop()
        assert processed == ["running"]
        assert cancelled.is_set()
        assert closed == [True]
        with pytest.raises(RuntimeError):
            queue.submit("late", analysis_attempt_id="a3")
        queue.stop()  # Idempotent, including resource cleanup.
        assert closed == [True]
    finally:
        cancelled.set()
        queue.stop()


# Prüft, dass das Herunterfahren auch bei einem nicht reagierenden Worker zeitlich begrenzt
# bleibt.
def test_shutdown_has_a_bound_even_if_worker_ignores_cancellation():
    entered, release = Event(), Event()

    class Worker:
        # Simuliert einen Worker, der trotz Abbruchanforderung zunächst weiterläuft.
        def process_recording(self, *args, **kwargs):
            entered.set()
            release.wait(5)

    queue = AnalysisQueue(Worker(), shutdown_grace_seconds=0.01, shutdown_timeout_seconds=0.01)
    queue.start()
    try:
        queue.submit("running", analysis_attempt_id="a1")
        assert entered.wait(2)
        with pytest.raises(RuntimeError, match="beendet"):
            queue.stop()
        # The still-running queue must not be replaced with a new worker.
        with pytest.raises(RuntimeError):
            queue.start()
    finally:
        release.set()
        queue._thread.join(timeout=2)
        queue.stop()
