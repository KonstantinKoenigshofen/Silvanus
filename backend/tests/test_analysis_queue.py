
import pytest
from threading import Event, Thread, get_ident
from unittest.mock import Mock

from app.workers.analysis_queue import AnalysisQueue


def test_queue_processes_recording_in_background():
    # Arrange
    processed = Event()

    # ID des Threads, der den Test ausführt
    main_thread_id = get_ident()

    # Hier merken wir uns den ausführenden Thread
    processing_thread_ids = []

    def fake_processing(recording_id, *, reanalyze=False):
        processing_thread_ids.append(get_ident())
        processed.set()
        return 2

    # Unseren echten AnalysisWorker simulieren
    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    try:
        # Act: Auftrag einreichen
        accepted = queue.submit(
            "recording-123",
            reanalyze=False,
        )

        # Assert 1: Auftrag wurde angenommen
        assert accepted is True

        # Assert 2: Hintergrundverarbeitung findet statt
        assert processed.wait(timeout=5)

        # Assert 3: Worker wurde korrekt aufgerufen
        worker.process_recording.assert_called_once_with(
            "recording-123",
            reanalyze=False,
        )

        # Assert 4: Verarbeitung lief NICHT
        # auf dem aufrufenden Thread
        assert processing_thread_ids[0] != main_thread_id

    finally:
        # Auch bei einem Testfehler aufräumen
        queue.stop()



def test_queue_processes_multiple_recordings_in_fifo_order():
    # Arrange
    first_started = Event()
    release_first = Event()

    processed = []

    def fake_processing(recording_id, *, reanalyze=False):
        # Ersten Auftrag absichtlich blockieren
        if recording_id == "recording-a":
            first_started.set()

            if not release_first.wait(timeout=5):
                raise TimeoutError(
                    "Erster Auftrag wurde nicht freigegeben"
                )

        processed.append((recording_id, reanalyze))

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    try:
        # Act: Ersten Auftrag einreichen
        assert queue.submit("recording-a") is True

        # Warten, bis Aufnahme A verarbeitet wird
        assert first_started.wait(timeout=5)

        # Während A noch läuft, B und C einreihen
        assert queue.submit(
            "recording-b",
            reanalyze=True,
        ) is True

        assert queue.submit("recording-c") is True

        # A blockiert noch: Kein Auftrag ist fertig
        assert processed == []

    finally:
        # Aufnahme A freigeben und Queue beenden
        release_first.set()
        queue.stop()

    # Assert: Reihenfolge überprüfen
    assert processed == [
        ("recording-a", False),
        ("recording-b", True),
        ("recording-c", False),
    ]

    assert worker.process_recording.call_count == 3



def test_queue_rejects_duplicate_recordings():
    # Arrange
    first_started = Event()
    release_first = Event()

    processed = []

    def fake_processing(recording_id, *, reanalyze=False):
        if recording_id == "recording-a":
            first_started.set()

            # Aufnahme A bleibt zunächst in Bearbeitung
            if not release_first.wait(timeout=5):
                raise TimeoutError(
                    "Aufnahme A wurde nicht freigegeben"
                )

        processed.append((recording_id, reanalyze))

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    try:
        # 1. Aufnahme A einreichen
        assert queue.submit("recording-a") is True

        # Warten, bis A tatsächlich verarbeitet wird
        assert first_started.wait(timeout=5)

        # 2. A läuft bereits -> Duplikat ablehnen
        assert queue.submit(
            "recording-a",
            reanalyze=True,
        ) is False

        # 3. Aufnahme B in die Warteschlange legen
        assert queue.submit("recording-b") is True

        # 4. B wartet bereits -> Duplikat ablehnen
        assert queue.submit(
            "recording-b",
            reanalyze=True,
        ) is False

    finally:
        # Blockierte Analyse freigeben
        release_first.set()

        # Aufträge kontrolliert abarbeiten und stoppen
        queue.stop()

    # Assert: Jede Aufnahme wurde genau einmal bearbeitet
    assert processed == [
        ("recording-a", False),
        ("recording-b", False),
    ]

    assert worker.process_recording.call_count == 2



def test_queue_continues_after_processing_error():
    # Arrange
    first_started = Event()
    release_first = Event()
    second_processed = Event()

    processed = []

    def fake_processing(recording_id, *, reanalyze=False):
        processed.append(recording_id)

        if recording_id == "recording-a":
            first_started.set()

            # Erste Analyse kontrolliert blockieren
            if not release_first.wait(timeout=5):
                raise TimeoutError(
                    "Aufnahme A wurde nicht freigegeben"
                )

            # BirdNET-Fehler simulieren
            raise RuntimeError("BirdNET inference failed")

        if recording_id == "recording-b":
            second_processed.set()

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    try:
        # Aufnahme A starten
        assert queue.submit("recording-a") is True
        assert first_started.wait(timeout=5)

        # Aufnahme B einreihen, während A noch läuft
        assert queue.submit("recording-b") is True

        # A freigeben -> A wirft eine Exception
        release_first.set()

        # B muss TROTZ des Fehlers verarbeitet werden
        assert second_processed.wait(timeout=3)

    finally:
        release_first.set()
        queue.stop()

    # Beide Aufträge wurden ausgeführt
    assert processed == [
        "recording-a",
        "recording-b",
    ]

    assert worker.process_recording.call_count == 2



def test_queue_rejects_submissions_during_shutdown(monkeypatch):
    # Arrange
    processing_started = Event()
    release_processing = Event()
    shutdown_started = Event()

    def fake_processing(recording_id, *, reanalyze=False):
        processing_started.set()

        # Laufende Analyse kontrolliert blockieren
        if not release_processing.wait(timeout=5):
            raise TimeoutError(
                "Aufnahme wurde nicht freigegeben"
            )

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)

    # Beobachten, wann das Stoppsignal eingereiht wird
    original_put = queue._tasks.put

    def observed_put(task):
        original_put(task)

        if task is None:
            shutdown_started.set()

    monkeypatch.setattr(queue._tasks, "put", observed_put)

    queue.start()

    # stop() läuft parallel auf einem zweiten Thread
    stopping_thread = Thread(target=queue.stop)

    try:
        # 1. Aufnahme A starten
        assert queue.submit("recording-a") is True
        assert processing_started.wait(timeout=5)

        # 2. Herunterfahren beginnen
        stopping_thread.start()

        # Warten, bis das Stoppsignal eingereiht wurde
        assert shutdown_started.wait(timeout=5)

        # 3. Nach Beginn des Herunterfahrens
        # darf kein weiterer Auftrag angenommen werden
        with pytest.raises(RuntimeError):
            queue.submit("recording-b")

    finally:
        # Laufende Analyse freigeben
        release_processing.set()

        if stopping_thread.ident is not None:
            stopping_thread.join(timeout=5)
        else:
            queue.stop()

    # 4. Hintergrundthread wurde beendet
    assert not stopping_thread.is_alive()

    # 5. Nur Aufnahme A wurde verarbeitet
    worker.process_recording.assert_called_once_with(
        "recording-a",
        reanalyze=False,
    )


def test_queue_stop_waits_for_pending_recordings():
    # Arrange
    first_started = Event()
    release_first = Event()

    second_started = Event()
    release_second = Event()

    stop_finished = Event()
    completed = []

    def fake_processing(recording_id, *, reanalyze=False):
        if recording_id == "recording-a":
            first_started.set()

            if not release_first.wait(timeout=5):
                raise TimeoutError("Aufnahme A blockiert")

        elif recording_id == "recording-b":
            second_started.set()

            if not release_second.wait(timeout=5):
                raise TimeoutError("Aufnahme B blockiert")

        completed.append(recording_id)

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    def stop_queue():
        queue.stop()
        stop_finished.set()

    stopping_thread = Thread(
        target=stop_queue,
        daemon=True,
    )

    try:
        # 1. Aufnahme A starten
        assert queue.submit("recording-a") is True
        assert first_started.wait(timeout=5)

        # 2. Aufnahme B wartet hinter A
        assert queue.submit("recording-b") is True

        # 3. Herunterfahren parallel anfordern
        stopping_thread.start()

        # 4. Aufnahme A abschließen
        release_first.set()

        # 5. Aufnahme B muss noch verarbeitet werden
        assert second_started.wait(timeout=5)

        # 6. B ist blockiert:
        # stop() darf noch NICHT fertig sein
        assert not stop_finished.is_set()

        # 7. Auch B abschließen
        release_second.set()

        # 8. Erst jetzt darf stop() zurückkehren
        assert stop_finished.wait(timeout=5)

    finally:
        # Bei Testfehlern blockierte Threads freigeben
        release_first.set()
        release_second.set()

        if stopping_thread.ident is not None:
            stopping_thread.join(timeout=5)
        else:
            queue.stop()

    # Assert: Beide Aufnahmen vollständig verarbeitet
    assert completed == [
        "recording-a",
        "recording-b",
    ]

    assert worker.process_recording.call_count == 2
    assert not stopping_thread.is_alive()

    # Nach dem Stoppen dürfen keine neuen
    # Aufträge mehr angenommen werden
    with pytest.raises(RuntimeError):
        queue.submit("recording-c")



def test_queue_forwards_analysis_attempt_id_to_worker():
    from threading import Event

    from app.workers.analysis_queue import AnalysisQueue

    class FakeWorker:
        def __init__(self):
            self.received = None
            self.finished = Event()

        def process_recording(
            self,
            recording_id,
            *,
            reanalyze=False,
            analysis_attempt_id=None,
        ):
            self.received = (
                recording_id,
                reanalyze,
                analysis_attempt_id,
            )
            self.finished.set()

    worker = FakeWorker()
    queue = AnalysisQueue(worker)
    queue.start()

    try:
        accepted = queue.submit(
            "recording-123",
            reanalyze=True,
            analysis_attempt_id="attempt-2",
        )

        assert accepted is True
        assert worker.finished.wait(timeout=2)

        assert worker.received == (
            "recording-123",
            True,
            "attempt-2",
        )

    finally:
        queue.stop()
