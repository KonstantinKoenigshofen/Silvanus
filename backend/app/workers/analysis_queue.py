
import logging
from queue import Queue
from threading import Lock, Thread


logger = logging.getLogger(__name__)


class AnalysisQueue:
    def __init__(self, worker):
        self.worker = worker

        self._tasks: Queue[
            tuple[str, bool, str | None] | None
        ] = Queue()

        self._thread: Thread | None = None

        self._pending_ids: set[str] = set()
        self._pending_lock = Lock()

        # NEU: Status des Herunterfahrens
        self._stopping = False

    def start(self) -> None:
        """Startet die Hintergrundverarbeitung."""

        with self._pending_lock:
            if self._thread is not None:
                return

            self._stopping = False

            self._thread = Thread(
                target=self._run,
                name="ecosense-analysis-worker",
                daemon=True,
            )

            self._thread.start()


    def submit(
        self,
        recording_id: str,
        *,
        reanalyze: bool = False,
        analysis_attempt_id: str | None = None,
    ) -> bool:
        """Reiht einen Auftrag ein, sofern er zulässig ist."""

        with self._pending_lock:
            if (
                self._stopping
                or self._thread is None
                or not self._thread.is_alive()
            ):
                raise RuntimeError(
                    "AnalysisQueue ist nicht gestartet "
                    "oder wird heruntergefahren"
                )

            if recording_id in self._pending_ids:
                return False

            self._pending_ids.add(recording_id)

            self._tasks.put(
                (
                    recording_id,
                    reanalyze,
                    analysis_attempt_id,
                )
            )

            return True

    def _run(self) -> None:
        """Verarbeitet Aufträge nacheinander."""

        while True:
            task = self._tasks.get()

            try:
                if task is None:
                    return


                recording_id, reanalyze, analysis_attempt_id = task

                try:
                    if analysis_attempt_id is None:
                        # Bestehende Aufrufe bleiben kompatibel.
                        self.worker.process_recording(
                            recording_id,
                            reanalyze=reanalyze,
                        )
                    else:
                        # Neuer Auftrag mit Analysekennung.
                        self.worker.process_recording(
                            recording_id,
                            reanalyze=reanalyze,
                            analysis_attempt_id=analysis_attempt_id,
                        )


                except Exception:
                    logger.exception(
                        "Analyse der Aufnahme %s fehlgeschlagen",
                        recording_id,
                    )

                finally:
                    with self._pending_lock:
                        self._pending_ids.discard(recording_id)

            finally:
                self._tasks.task_done()

    def stop(self) -> None:
        """Beendet die Hintergrundverarbeitung kontrolliert."""

        # 1. Herunterfahren atomar einleiten
        with self._pending_lock:
            thread = self._thread

            if thread is None:
                return

            if not self._stopping:
                self._stopping = True
                self._tasks.put(None)

        # 2. Außerhalb des Locks auf den Thread warten
        thread.join()

        # 3. Aufräumen
        with self._pending_lock:
            if self._thread is thread:
                self._thread = None
