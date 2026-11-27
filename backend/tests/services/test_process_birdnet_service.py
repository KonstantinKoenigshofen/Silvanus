"""Real spawned processes, but no model downloads or inference."""
import json
import os
import subprocess
import sys
from threading import Thread
import time

import psutil
import pytest

from tests.analysis_examples import analysis_result

from app.services.birdnet.process_birdnet_service import (
    AnalysisCancelledError,
    AnalysisProcessError,
    ProcessBirdNETService,
)


# Das Ersatzmodell läuft tatsächlich im Kindprozess. Über den Eingabepfad
# wählt der Test ein Verhalten wie Hängenbleiben und beobachtet dann den echten Prozessabbruch.
# Simuliert im Kindprozess verschiedene Analyseausgänge bis hin zum Prozessabsturz.
class FakeAudioService:
    # Initialisiert den Aufrufzähler des simulierten Dienstes im Kindprozess.
    def __init__(self):
        self.calls = 0

    # Simuliert anhand der Eingabedatei eine erfolgreiche, hängende oder fehlerhafte Berechnung.
    def analyze(self, path):
        self.calls += 1
        if path.stem == "crash":
            os._exit(17)
        if path.stem == "error":
            raise ValueError("simulated inference error")
        if path.stem == "hang":
            child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(300)"])
            path.with_suffix(".started").write_text(json.dumps([os.getpid(), child.pid]))
            time.sleep(300)
        result = [{"species_name": f"{os.getpid()}:{self.calls}",
                   "start_seconds": 0.0, "end_seconds": 1.0, "confidence": 0.9}]
        return analysis_result(result * (20000 if path.stem == "large" else 1))


# Wartet begrenzt darauf, dass die erwartete Prozessbedingung eintritt.
def wait_for(predicate, timeout=5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.02)
    assert predicate(), "Expected state was not reached in time"


# Prüft anhand der Prozesskennungen, dass die überwachten Prozesse beendet wurden.
def assert_processes_gone(pids):
    wait_for(lambda: all(not psutil.pid_exists(pid) for pid in pids))


# Prüft verzögerten Prozessstart und Wiederverwendung des Modellzustands zwischen Aufnahmen.
def test_process_is_lazy_and_reuses_model_service_between_recordings(tmp_path):
    service = ProcessBirdNETService(service_factory=FakeAudioService, timeout_seconds=5)
    try:
        assert service.process_id is None
        first = service.analyze(tmp_path / "one.wav")
        second = service.analyze(tmp_path / "two.wav")
        pid, count = first["detections"][0]["species_name"].split(":")
        assert count == "1"
        assert second["detections"][0]["species_name"] == f"{pid}:2"
        assert int(pid) != os.getpid()
    finally:
        service.close()
    assert_processes_gone([int(pid)])


# Prüft, dass ein Timeout den gesamten Prozessbaum beendet und die nächste Analyse frisch
# startet.
def test_timeout_kills_entire_tree_and_next_recording_gets_a_fresh_process(tmp_path):
    service = ProcessBirdNETService(service_factory=FakeAudioService, timeout_seconds=2)
    try:
        started = time.monotonic()
        with pytest.raises(TimeoutError):
            service.analyze(tmp_path / "hang.wav")
        assert time.monotonic() - started < 7
        pids = json.loads((tmp_path / "hang.started").read_text())
        assert_processes_gone(pids)
        assert service.analyze(tmp_path / "next.wav")
    finally:
        service.close()


# Prüft, dass die nächste Aufnahme nach einem Prozessabsturz oder Modellfehler bearbeitet werden
# kann.
@pytest.mark.parametrize("name", ["crash", "error"])
def test_crash_or_inference_error_does_not_poison_next_analysis(tmp_path, name):
    service = ProcessBirdNETService(service_factory=FakeAudioService, timeout_seconds=5)
    try:
        with pytest.raises(AnalysisProcessError):
            service.analyze(tmp_path / f"{name}.wav")
        assert service.analyze(tmp_path / "next.wav")
    finally:
        service.close()


# Prüft, dass das Herunterfahren laufende Berechnungen abbricht und spätere Aufträge ablehnt.
def test_shutdown_cancels_running_inference_and_rejects_later_work(tmp_path):
    service = ProcessBirdNETService(service_factory=FakeAudioService, timeout_seconds=60)
    errors = []

    # Startet die blockierende Analyse im Hintergrund und hält den gemeldeten Abbruch fest.
    def analyze():
        try:
            service.analyze(tmp_path / "hang.wav")
        except Exception as error:
            errors.append(error)

    thread = Thread(target=analyze, daemon=True)
    thread.start()
    try:
        wait_for(lambda: (tmp_path / "hang.started").exists())
        pids = json.loads((tmp_path / "hang.started").read_text())
        service.cancel()
        thread.join(timeout=5)
        assert not thread.is_alive()
        assert len(errors) == 1 and isinstance(errors[0], AnalysisCancelledError)
        assert_processes_gone(pids)
        with pytest.raises(AnalysisCancelledError):
            service.analyze(tmp_path / "later.wav")
    finally:
        service.cancel()
        thread.join(timeout=5)
        service.close()


# Prüft, dass auch große Ergebnisse die Kommunikation mit dem Kindprozess nicht blockieren.
def test_large_result_does_not_block_process_communication(tmp_path):
    service = ProcessBirdNETService(service_factory=FakeAudioService, timeout_seconds=5)
    try:
        assert len(service.analyze(tmp_path / "large.wav")["detections"]) == 20000
    finally:
        service.close()


# Prüft die Ablehnung ungeeigneter Werte für das Analysezeitlimit.
@pytest.mark.parametrize("timeout", [0, -1, float("nan"), float("inf"), True])
def test_invalid_timeout_is_rejected(timeout):
    with pytest.raises(ValueError):
        ProcessBirdNETService(timeout_seconds=timeout)
