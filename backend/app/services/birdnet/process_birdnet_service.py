"""Reusable, killable inference process; SQLite remains in the backend."""
import json
import logging
import math
import multiprocessing
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event, Lock
import time

from app.services.birdnet.process_tree import WindowsJob, terminate_process_tree
from app.analysis_result import AnalysisResult


logger = logging.getLogger(__name__)


class AnalysisCancelledError(RuntimeError):
    pass


class AnalysisProcessError(RuntimeError):
    pass


def create_birdnet_service():
    # Dieser Aufruf findet im Kindprozess beim ersten Auftrag statt. Der API-Start lädt dadurch noch kein Modell.
    from app.services.birdnet.birdnet_service import BirdNETService, MODEL_TYPE, MODEL_FORMAT, MODEL_RUNTIME
    import birdnet

    return BirdNETService(model=birdnet.load(MODEL_TYPE, "2.4", MODEL_FORMAT, library=MODEL_RUNTIME))


def _write_json(path: Path, value) -> None:
    # Erst die fertige Datei bekommt ihren endgültigen Namen. Der andere Prozess
    # kann so beim Lesen keinen halb geschriebenen Auftrag oder Ergebnistext erwischen.
    staging = path.with_suffix(".tmp")
    staging.write_text(json.dumps(value, allow_nan=False), encoding="utf-8")
    staging.replace(path)


def _serve(directory: str, service_factory) -> None:
    if os.name != "nt":
        os.setsid()
    root = Path(directory)
    request = root / "request.json"
    result = root / "result.json"
    service = None
    # Hier läuft der Kindprozess. Er liest einen WAV-Pfad aus request.json und legt
    # die Antwort in result.json ab. Das geladene Modell bleibt für den nächsten Auftrag im Speicher.
    while True:
        if not request.exists():
            time.sleep(0.05)
            continue
        path = Path(json.loads(request.read_text(encoding="utf-8")))
        request.unlink()
        try:
            if service is None:
                service = service_factory()
            analysis = service.analyze(path)
            _write_json(result, {"ok": True, "analysis": analysis})
        except Exception:
            logger.exception("BirdNET-Analyse im separaten Prozess fehlgeschlagen")
            _write_json(result, {"ok": False})


class ProcessBirdNETService:
    """One sequential caller; cancel() is safe from the shutdown thread.

    Atomic files keep large results out of pipes: a partial IPC frame must not
    turn a timed wait into an unbounded recv(). After failure the entire process
    tree and its private communication directory are discarded.
    """

    def __init__(self, *, timeout_seconds=600.0, service_factory=create_birdnet_service):
        if (
            isinstance(timeout_seconds, bool)
            or not isinstance(timeout_seconds, (int, float))
            or not math.isfinite(timeout_seconds) or timeout_seconds <= 0
        ):
            raise ValueError("Analysezeitlimit muss endlich und größer als null sein")
        self.timeout_seconds = float(timeout_seconds)
        self._factory = service_factory
        self._cancelled = Event()
        self._lock = Lock()
        self._process = None
        self._job = None
        self._directory = None

    @property
    def process_id(self):
        return self._process.pid if self._process is not None else None

    def _start(self):
        if self._process is not None and self._process.is_alive():
            return
        self._discard()
        self._directory = TemporaryDirectory(prefix="silvanus-analysis-")
        process = multiprocessing.get_context("spawn").Process(
            target=_serve, args=(self._directory.name, self._factory),
            name="silvanus-birdnet", daemon=False,
        )
        process.start()
        self._process = process
        if os.name == "nt":
            self._job = WindowsJob(process)

    def analyze(self, audio_path: Path) -> AnalysisResult:
        with self._lock:
            if self._cancelled.is_set():
                raise AnalysisCancelledError("Analyse wegen Backend-Stopp abgebrochen")
            # Das Zeitlimit beginnt schon vor einem möglichen Prozessstart. Auch das erste
            # Laden des Modells muss also innerhalb dieser Frist fertig werden.
            deadline = time.monotonic() + self.timeout_seconds
            try:
                self._start()
                root = Path(self._directory.name)
                result_path = root / "result.json"
                result_path.unlink(missing_ok=True)
                _write_json(root / "request.json", str(audio_path))
                while True:
                    if self._cancelled.is_set():
                        raise AnalysisCancelledError("Analyse wegen Backend-Stopp abgebrochen")
                    if time.monotonic() >= deadline:
                        raise TimeoutError(f"Analysezeitlimit von {self.timeout_seconds:g} Sekunden überschritten")
                    if result_path.exists():
                        result = json.loads(result_path.read_text(encoding="utf-8"))
                        result_path.unlink()
                        if not result["ok"]:
                            raise AnalysisProcessError("BirdNET-Analyse fehlgeschlagen")
                        return result["analysis"]
                    if not self._process.is_alive():
                        raise AnalysisProcessError("BirdNET-Prozess unerwartet beendet")
                    self._cancelled.wait(min(0.05, max(0, deadline - time.monotonic())))
            except BaseException:
                # Nach einem Fehler räumt das Backend Prozess und Austauschdateien gemeinsam
                # auf. Der nächste Auftrag startet so mit einem frischen Kindprozess.
                self._discard()
                raise

    def cancel(self):
        self._cancelled.set()

    def _discard(self):
        if self._process is not None:
            terminate_process_tree(self._process, self._job)
            self._process = self._job = None
        if self._directory is not None:
            self._directory.cleanup()
            self._directory = None

    def close(self):
        self.cancel()
        with self._lock:
            self._discard()
