# Übergibt Analyseaufträge außerhalb der HTTP-Anfragen nacheinander an den Worker.

import logging
import math
from queue import Queue
from threading import Lock, Thread


logger = logging.getLogger(__name__)


# Verwaltet Auftragsreihenfolge und Duplikatsperre sowie Start und Ende des
# Hintergrundthreads.
class AnalysisQueue:
    # Verbindet den Worker mit einer leeren Warteschlange und den Regeln fürs Herunterfahren.
    def __init__(self, worker, *, cancel=None, close=None,
                 shutdown_grace_seconds=2.0, shutdown_timeout_seconds=10.0):
        for value in (shutdown_grace_seconds, shutdown_timeout_seconds):
            if isinstance(value, bool) or not math.isfinite(value) or value <= 0:
                raise ValueError("Shutdown-Zeitlimits müssen endlich und positiv sein")
        self.worker = worker
        self._cancel = cancel or (lambda: None)
        self._close = close or (lambda: None)
        self._shutdown_grace = shutdown_grace_seconds
        self._shutdown_timeout = shutdown_timeout_seconds
        # In der Queue stehen Paare aus Aufnahme-ID und Versuchs-ID. Die WAV bleibt auf der Platte.
        # None ist das Stoppsignal für den wartenden Thread.
        self._tasks: Queue[tuple[str, str] | None] = Queue()
        self._thread: Thread | None = None
        self._pending_ids: set[str] = set()
        self._pending_lock = Lock()
        self._stopping = False
        self._stop_lock = Lock()
        self._cleanup_thread: Thread | None = None

    # Liefert den Thread, dessen Ende die Datenbanksperre beim Herunterfahren abwarten muss.
    @property
    def shutdown_barrier(self):
        """Keep the database instance lock until any late writer has exited."""
        return self._cleanup_thread or self._thread

    # Wartet auf einen verspätet beendeten Worker und räumt dessen Ressourcen auf.
    def _finish_late_shutdown(self, thread):
        thread.join()
        try:
            self._close()
        except Exception:
            logger.exception("Aufräumen nach verspätetem Worker-Ende fehlgeschlagen")

    # Startet den Hintergrundthread, der die eingereihten Aufnahmen nacheinander verarbeitet.
    def start(self) -> None:
        with self._pending_lock:
            if self._stopping:
                raise RuntimeError("Eine gestoppte Queue darf nicht neu gestartet werden")
            if self._thread is not None:
                return
            self._stopping = False
            self._thread = Thread(
                target=self._run,
                name="silvanus-analysis-worker",
                daemon=True,
            )
            self._thread.start()

    # Reiht einen Analyseversuch ein und erkennt bereits vorgemerkte Aufnahmen.
    def submit(self, recording_id: str, *, analysis_attempt_id: str) -> bool:
        if not isinstance(analysis_attempt_id, str) or not analysis_attempt_id.strip():
            raise ValueError("Eine Analyseversuchskennung ist erforderlich")
        # Prüfen und Einreihen geschehen unter derselben Sperre. So können zwei
        # gleichzeitige HTTP-Anfragen dieselbe Aufnahme nicht doppelt in diese Queue legen.
        with self._pending_lock:
            if self._stopping or self._thread is None or not self._thread.is_alive():
                raise RuntimeError("AnalysisQueue ist nicht gestartet oder wird heruntergefahren")
            if recording_id in self._pending_ids:
                return False
            self._pending_ids.add(recording_id)
            self._tasks.put((recording_id, analysis_attempt_id))
            return True

    # Entnimmt Aufträge, übergibt sie dem Worker und gibt bearbeitete Aufnahme-IDs wieder frei.
    def _run(self) -> None:
        while True:
            # get() wartet, bis ein Auftrag da ist. Erst wenn process_recording zurückkehrt,
            # holt dieser eine Thread die nächste Aufnahme aus der Queue.
            task = self._tasks.get()
            try:
                if task is None:
                    return
                recording_id, analysis_attempt_id = task
                with self._pending_lock:
                    if self._stopping:
                        # The durable job stays queued for the next backend start.
                        return
                try:
                    self.worker.process_recording(
                        recording_id,
                        analysis_attempt_id=analysis_attempt_id,
                    )
                except Exception:
                    logger.exception("Analyse der Aufnahme %s fehlgeschlagen", recording_id)
                finally:
                    with self._pending_lock:
                        self._pending_ids.discard(recording_id)
            finally:
                self._tasks.task_done()

    # Beendet die Auftragsannahme und wartet begrenzt auf den laufenden Worker.
    def stop(self) -> None:
        with self._stop_lock:
            with self._pending_lock:
                thread = self._thread
                if thread is None:
                    return
                if not self._stopping:
                    self._stopping = True
                    self._tasks.put(None)
            # Der aktive Auftrag bekommt kurz Zeit zum Abschluss. Läuft er weiter, fordert
            # cancel() den Abbruch der BirdNET-Berechnung an. Wartende Aufträge bleiben in SQLite.
            thread.join(timeout=self._shutdown_grace)
            if thread.is_alive():
                self._cancel()
                thread.join(timeout=self._shutdown_timeout)
            if thread.is_alive():
                if self._cleanup_thread is None:
                    self._cleanup_thread = Thread(
                        target=self._finish_late_shutdown, args=(thread,),
                        name="silvanus-shutdown-cleanup", daemon=True,
                    )
                    self._cleanup_thread.start()
                raise RuntimeError("Analyseworker konnte nicht rechtzeitig beendet werden")
            self._close()
            with self._pending_lock:
                self._thread = None
                self._pending_ids.clear()
                self._tasks = Queue()
