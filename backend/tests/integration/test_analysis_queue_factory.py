# Prüft den verzögerten Modellstart und die BirdNET-Konfiguration im Inferenzprozess.

from unittest.mock import Mock

import birdnet

from app import config, main
from app.services.birdnet.birdnet_service import BirdNETService
from app.services.birdnet.process_birdnet_service import ProcessBirdNETService, create_birdnet_service
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.workers.analysis_queue import AnalysisQueue
from app.workers.analysis_worker import AnalysisWorker


# Das Erzeugen der Queue gehört zum Serverstart. Das Laden des großen Modells
# gehört zum ersten Auftrag im Kindprozess. Der Test prüft diese Trennung.
def test_factory_builds_queue_without_loading_birdnet(tmp_path, monkeypatch):
    db_path = tmp_path / "silvanus-test.db"
    monkeypatch.setattr(config, "DB_PATH", db_path)
    model_loader = Mock(side_effect=AssertionError("BirdNET was loaded too early"))
    monkeypatch.setattr(birdnet, "load", model_loader)
    queue = main.create_analysis_queue()
    assert isinstance(queue, AnalysisQueue)
    assert isinstance(queue.worker, AnalysisWorker)
    assert queue.worker.db_path == db_path
    service = queue.worker.analysis_service
    assert isinstance(service, RecordingAnalysisService)
    assert service.db_path == db_path
    assert service.upload_dir == config.UPLOAD_DIR
    assert isinstance(service.birdnet_service, ProcessBirdNETService)
    assert service.birdnet_service.process_id is None
    model_loader.assert_not_called()


# Prüft die an den Modelllader übergebene BirdNET-Version, das Format und die Laufzeit.
def test_child_factory_keeps_existing_birdnet_model_and_backend(monkeypatch):
    model = Mock()
    loader = Mock(return_value=model)
    monkeypatch.setattr(birdnet, "load", loader)
    service = create_birdnet_service()
    assert isinstance(service, BirdNETService)
    assert service.model is model
    loader.assert_called_once_with("acoustic", "2.4", "tf", library="litert")
