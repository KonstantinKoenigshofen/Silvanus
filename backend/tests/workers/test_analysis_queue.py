# Prüft Auftragsreihenfolge, Duplikatsperre und Herunterfahren des Hintergrundthreads.


import pytest
from threading import Event, Thread, get_ident
from unittest.mock import Mock

from app.workers.analysis_queue import AnalysisQueue


# Prüft anhand der Thread-ID, dass eingereichte Aufnahmen im Hintergrund bearbeitet werden.
def test_queue_processes_recording_in_background():
    # Arrange
    # Das Event meldet dem Test, dass der Worker gelaufen ist. Die Thread-ID zeigt
    # zusätzlich, dass dies außerhalb des aufrufenden Threads geschehen ist.
    processed = Event()

    # ID des Threads, der den Test ausführt
    main_thread_id = get_ident()

    # Hier merken wir uns den ausführenden Thread
    processing_thread_ids = []

    # Merkt sich den ausführenden Thread und signalisiert dem Test den Beginn der Bearbeitung.
    def fake_processing(recording_id, *, analysis_attempt_id):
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
        accepted = queue.submit('recording-123', analysis_attempt_id='attempt-123')

        # Assert 1: Auftrag wurde angenommen
        assert accepted is True

        # Assert 2: Hintergrundverarbeitung findet statt
        assert processed.wait(timeout=5)

        # Assert 3: Worker wurde korrekt aufgerufen
        worker.process_recording.assert_called_once_with('recording-123', analysis_attempt_id='attempt-123')

        # Assert 4: Verarbeitung lief NICHT
        # auf dem aufrufenden Thread
        assert processing_thread_ids[0] != main_thread_id

    finally:
        # Auch bei einem Testfehler aufräumen
        queue.stop()



# Prüft die Bearbeitung mehrerer Aufnahmen in der Reihenfolge ihrer Einreichung.
def test_queue_processes_multiple_recordings_in_fifo_order():
    # Arrange
    first_started = Event()
    release_first = Event()

    processed = []
    all_processed = Event()

    # Zeichnet die Reihenfolge der bearbeiteten Aufträge für den FIFO-Vergleich auf.
    def fake_processing(recording_id, *, analysis_attempt_id):
        # Ersten Auftrag absichtlich blockieren
        if recording_id == "recording-a":
            first_started.set()

            if not release_first.wait(timeout=5):
                raise TimeoutError(
                    "Erster Auftrag wurde nicht freigegeben"
                )

        processed.append((recording_id, analysis_attempt_id))
        if recording_id == "recording-c":
            all_processed.set()

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    try:
        # Act: Ersten Auftrag einreichen
        assert queue.submit('recording-a', analysis_attempt_id='attempt-a') is True

        # Warten, bis Aufnahme A verarbeitet wird
        assert first_started.wait(timeout=5)

        # Während A noch läuft, B und C einreihen
        assert queue.submit('recording-b', analysis_attempt_id='attempt-b') is True

        assert queue.submit('recording-c', analysis_attempt_id='attempt-c') is True

        # A blockiert noch: Kein Auftrag ist fertig
        assert processed == []
        release_first.set()
        assert all_processed.wait(3)

    finally:
        # Aufnahme A freigeben und Queue beenden
        release_first.set()
        queue.stop()

    # Assert: Reihenfolge überprüfen
    assert processed == [
        ("recording-a", "attempt-a"),
        ("recording-b", "attempt-b"),
        ("recording-c", "attempt-c"),
    ]

    assert worker.process_recording.call_count == 3



# Prüft die Ablehnung eines zweiten Auftrags für eine bereits vorgemerkte Aufnahme.
def test_queue_rejects_duplicate_recordings():
    # Arrange
    first_started = Event()
    release_first = Event()

    processed = []
    all_processed = Event()

    # Hält den ersten Auftrag aktiv, damit der Test eine zweite Einreichung versuchen kann.
    def fake_processing(recording_id, *, analysis_attempt_id):
        if recording_id == "recording-a":
            first_started.set()

            # Aufnahme A bleibt zunächst in Bearbeitung
            if not release_first.wait(timeout=5):
                raise TimeoutError(
                    "Aufnahme A wurde nicht freigegeben"
                )

        processed.append((recording_id, analysis_attempt_id))
        if recording_id == "recording-b":
            all_processed.set()

    worker = Mock()
    worker.process_recording.side_effect = fake_processing

    queue = AnalysisQueue(worker=worker)
    queue.start()

    try:
        # 1. Aufnahme A einreichen
        assert queue.submit('recording-a', analysis_attempt_id='attempt-a') is True

        # Warten, bis A tatsächlich verarbeitet wird
        assert first_started.wait(timeout=5)

        # 2. A läuft bereits -> Duplikat ablehnen
        assert queue.submit('recording-a', analysis_attempt_id='attempt-a') is False

        # 3. Aufnahme B in die Warteschlange legen
        assert queue.submit('recording-b', analysis_attempt_id='attempt-b') is True

        # 4. B wartet bereits -> Duplikat ablehnen
        assert queue.submit('recording-b', analysis_attempt_id='attempt-b') is False
        release_first.set()
        assert all_processed.wait(3)

    finally:
        # Blockierte Analyse freigeben
        release_first.set()

        # Aufträge kontrolliert abarbeiten und stoppen
        queue.stop()

    # Assert: Jede Aufnahme wurde genau einmal bearbeitet
    assert processed == [
        ("recording-a", "attempt-a"),
        ("recording-b", "attempt-b"),
    ]

    assert worker.process_recording.call_count == 2



# Prüft, dass die Warteschlange nach einem Fehler mit dem nächsten Auftrag fortfährt.
def test_queue_continues_after_processing_error():
    # Arrange
    first_started = Event()
    release_first = Event()
    second_processed = Event()

    processed = []

    # Simuliert einen fehlerhaften Auftrag und macht die spätere Bearbeitung weiterer Aufträge
    # sichtbar.
    def fake_processing(recording_id, *, analysis_attempt_id):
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
        assert queue.submit('recording-a', analysis_attempt_id='attempt-a') is True
        assert first_started.wait(timeout=5)

        # Aufnahme B einreihen, während A noch läuft
        assert queue.submit('recording-b', analysis_attempt_id='attempt-b') is True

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



# Prüft, dass die Queue während des Herunterfahrens keine neuen Aufgaben annimmt.
def test_queue_rejects_submissions_during_shutdown(monkeypatch):
    # Arrange
    processing_started = Event()
    release_processing = Event()
    shutdown_started = Event()

    # Hält den Worker im aktiven Auftrag, während die Queue mit dem Herunterfahren beginnt.
    def fake_processing(recording_id, *, analysis_attempt_id):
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

    # Meldet, wann das Stoppsignal in die Queue gestellt wurde.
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
        assert queue.submit('recording-a', analysis_attempt_id='attempt-a') is True
        assert processing_started.wait(timeout=5)

        # 2. Herunterfahren beginnen
        stopping_thread.start()

        # Warten, bis das Stoppsignal eingereiht wurde
        assert shutdown_started.wait(timeout=5)

        # 3. Nach Beginn des Herunterfahrens
        # darf kein weiterer Auftrag angenommen werden
        with pytest.raises(RuntimeError):
            queue.submit('recording-b', analysis_attempt_id='attempt-b')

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
    worker.process_recording.assert_called_once_with('recording-a', analysis_attempt_id='attempt-a')


# Prüft, dass ein laufender Auftrag während der Schonfrist enden kann und wartende
# zurückbleiben.
def test_queue_stop_finishes_current_job_during_grace_but_leaves_pending_jobs(monkeypatch):
    entered, release, stopping = Event(), Event(), Event()
    processed = []
    cancel = Mock()

    # Synchronisiert den laufenden Auftrag mit dem Herunterfahren der Queue.
    def process(recording_id, **kwargs):
        entered.set()
        assert release.wait(5)
        processed.append(recording_id)

    worker = Mock()
    worker.process_recording.side_effect = process
    queue = AnalysisQueue(worker, cancel=cancel, shutdown_grace_seconds=2)
    original_put = queue._tasks.put

    # Beobachtet das Einreihen des Stoppsignals und gibt es an die echte Queue weiter.
    def put(task):
        original_put(task)
        if task is None:
            stopping.set()

    monkeypatch.setattr(queue._tasks, "put", put)
    queue.start()
    thread = Thread(target=queue.stop)
    try:
        queue.submit("a", analysis_attempt_id="a1")
        assert entered.wait(2)
        queue.submit("b", analysis_attempt_id="b1")
        thread.start()
        assert stopping.wait(2)
        release.set()
        thread.join(timeout=3)
        assert not thread.is_alive()
        assert processed == ["a"]
        cancel.assert_not_called()
    finally:
        release.set()
        if thread.ident is not None:
            thread.join(timeout=5)
        queue.stop()


# Prüft, dass die Versuchskennung zusammen mit der Aufnahme-ID beim Worker ankommt.
def test_queue_forwards_analysis_attempt_id_to_worker():
    finished = Event()
    worker = Mock()
    worker.process_recording.side_effect = lambda *args, **kwargs: finished.set()
    queue = AnalysisQueue(worker)
    queue.start()
    try:
        assert queue.submit('recording-123', analysis_attempt_id='attempt-2')
        assert finished.wait(timeout=2)
    finally:
        queue.stop()
    worker.process_recording.assert_called_once_with('recording-123', analysis_attempt_id='attempt-2')


# Prüft die Zurückweisung eines Auftrags ohne verwendbare Versuchskennung.
@pytest.mark.parametrize("attempt_id", ["", "   ", None])
def test_queue_rejects_missing_attempt_id(attempt_id):
    queue = AnalysisQueue(Mock())
    queue.start()
    try:
        with pytest.raises(ValueError):
            queue.submit('recording-123', analysis_attempt_id=attempt_id)
    finally:
        queue.stop()
