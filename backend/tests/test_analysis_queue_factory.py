
from unittest.mock import Mock, call

from app import main
from app.services.recording_analysis_service import (
    RecordingAnalysisService,
)
from app.workers.analysis_queue import AnalysisQueue
from app.workers.analysis_worker import AnalysisWorker
from app.services.birdnet_model_provider import (
    BirdNETModelProvider,
)


def test_factory_builds_queue_without_loading_birdnet(
    tmp_path,
    monkeypatch,
):
    # Arrange: Isolierter Datenbankpfad
    db_path = tmp_path / "silvanus-test.db"
    monkeypatch.setattr(main, "DB_PATH", db_path)

    # Das Modell darf während des Factory-Aufrufs
    # ausdrücklich NICHT geladen werden.
    model_loader = Mock(
        side_effect=AssertionError(
            "BirdNET wurde zu früh geladen"
        )
    )

    monkeypatch.setattr(
        main,
        "load_birdnet_model",
        model_loader,
        raising=False,
    )

    # Act
    analysis_queue = main.create_analysis_queue()

    # Assert 1: Echte Queue erzeugt
    assert isinstance(analysis_queue, AnalysisQueue)

    # Assert 2: Queue enthält echten Worker
    worker = analysis_queue.worker
    assert isinstance(worker, AnalysisWorker)
    assert worker.db_path == db_path

    # Assert 3: Worker enthält unseren AnalysisService
    analysis_service = worker.analysis_service

    assert isinstance(
        analysis_service,
        RecordingAnalysisService,
    )
    assert analysis_service.db_path == db_path

    # Assert 4: BirdNET-Service ist angeschlossen
    assert callable(
        analysis_service.birdnet_service.analyze
    )

    # Assert 5: Modell wurde NICHT geladen
    model_loader.assert_not_called()



def test_lazy_birdnet_model_loads_once_and_reuses_model():
    # Arrange: Ein simuliertes BirdNET-Modell
    fake_model = Mock()

    fake_model.predict.side_effect = [
        "prediction-a",
        "prediction-b",
    ]

    # Wir zählen, wie oft das Modell geladen wird
    model_loader = Mock(return_value=fake_model)

    provider = BirdNETModelProvider(
        loader=model_loader,
    )

    lazy_model = main.LazyBirdNETModel(
        provider=provider,
    )

    # Assert 1: Konstruktion lädt noch kein Modell
    model_loader.assert_not_called()

    # Act 1: Erste Vorhersage
    result_a = lazy_model.predict(
        "birds-a.wav",
        n_workers=1,
    )

    # Assert 2: Modell wurde genau einmal geladen
    assert result_a == "prediction-a"
    model_loader.assert_called_once_with()

    # Act 2: Zweite Vorhersage
    result_b = lazy_model.predict(
        "birds-b.wav",
        n_workers=1,
    )

    # Assert 3: Modell wurde wiederverwendet
    assert result_b == "prediction-b"
    model_loader.assert_called_once_with()

    # Assert 4: Beide Aufrufe erreichten dasselbe Modell
    assert fake_model.predict.call_args_list == [
        call("birds-a.wav", n_workers=1),
        call("birds-b.wav", n_workers=1),
    ]
