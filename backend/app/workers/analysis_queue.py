import logging
from queue import Queue
from threading import Lock, Thread


logger = logging.getLogger(__name__)


class AnalysisQueue:
    def __init__(self, worker):
        self.worker = worker
        self._tasks: Queue[tuple[str, str] | None] = Queue()
        self._thread: Thread | None = None
        self._pending_ids: set[str] = set()
        self._pending_lock = Lock()
        self._stopping = False

    def start(self) -> None:
        with self._pending_lock:
            if self._thread is not None:
                return
            self._stopping = False
            self._thread = Thread(
                target=self._run,
                name="silvanus-analysis-worker",
                daemon=True,
            )
            self._thread.start()

    def submit(self, recording_id: str, *, analysis_attempt_id: str) -> bool:
        if not isinstance(analysis_attempt_id, str) or not analysis_attempt_id.strip():
            raise ValueError("Eine Analyseversuchskennung ist erforderlich")
        with self._pending_lock:
            if self._stopping or self._thread is None or not self._thread.is_alive():
                raise RuntimeError("AnalysisQueue ist nicht gestartet oder wird heruntergefahren")
            if recording_id in self._pending_ids:
                return False
            self._pending_ids.add(recording_id)
            self._tasks.put((recording_id, analysis_attempt_id))
            return True

    def _run(self) -> None:
        while True:
            task = self._tasks.get()
            try:
                if task is None:
                    return
                recording_id, analysis_attempt_id = task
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

    def stop(self) -> None:
        with self._pending_lock:
            thread = self._thread
            if thread is None:
                return
            if not self._stopping:
                self._stopping = True
                self._tasks.put(None)
        thread.join()
        with self._pending_lock:
            if self._thread is thread:
                self._thread = None
