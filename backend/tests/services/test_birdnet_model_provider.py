# Prüft Modellwiederverwendung, parallelen Zugriff und erneutes Laden nach Fehlern.


import pytest
from unittest.mock import Mock

from app.services.birdnet.birdnet_model_provider import (
    BirdNETModelProvider,
)

from concurrent.futures import ThreadPoolExecutor
from threading import Event, Lock



# Prüft, dass mehrere Zugriffe dieselbe geladene Modellinstanz verwenden.
def test_model_is_loaded_only_once():
    # Arrange: Ein simuliertes Modell
    fake_model = Mock()

    # Simulierte Funktion zum Laden des Modells
    loader = Mock(return_value=fake_model)

    provider = BirdNETModelProvider(loader=loader)

    # Modell darf noch nicht geladen sein
    loader.assert_not_called()

    # Act: Modell zweimal anfordern
    first_model = provider.get_model()
    second_model = provider.get_model()

    # Assert: Beide Aufrufe liefern dasselbe Modell
    assert first_model is fake_model
    assert second_model is fake_model

    # Die Ladefunktion wurde genau einmal ausgeführt
    loader.assert_called_once_with()



# Prüft, dass nach einem Ladefehler ein weiterer Ladeversuch möglich ist.
def test_failed_model_loading_can_be_retried():
    # Arrange: Simuliertes Modell
    fake_model = Mock()

    # Erster Ladeversuch scheitert,
    # zweiter Ladeversuch funktioniert.
    loader = Mock(
        side_effect=[
            RuntimeError("Model loading failed"),
            fake_model,
        ]
    )

    provider = BirdNETModelProvider(loader=loader)

    # Act & Assert: Erster Aufruf schlägt fehl
    with pytest.raises(
        RuntimeError,
        match="Model loading failed",
    ):
        provider.get_model()

    # Zweiter Aufruf funktioniert
    model = provider.get_model()

    assert model is fake_model

    # Dritter Aufruf verwendet den Cache
    cached_model = provider.get_model()

    assert cached_model is fake_model

    # Insgesamt nur zwei Ladeversuche
    assert loader.call_count == 2


# Mehrere gleichzeitige Aufrufer sollen dasselbe Modell erhalten. Deshalb ist
# die Zahl der Aufrufe des Laders hier aussagekräftiger als die Zahl der Threads.
def test_model_loaded_once_with_concurrent_requests():
    # Arrange
    fake_model = object()

    first_load_started = Event()
    second_load_started = Event()
    second_request_started = Event()
    release_loading = Event()

    call_count = 0
    count_lock = Lock()

    # Hält den ersten Ladevorgang gezielt offen, damit ein zweiter Thread gleichzeitig zugreifen
    # kann.
    def loader():
        nonlocal call_count

        with count_lock:
            call_count += 1

            if call_count == 2:
                second_load_started.set()

        first_load_started.set()

        # Hält den Loader offen, damit beide
        # Threads gleichzeitig anfragen können.
        if not release_loading.wait(timeout=5):
            raise TimeoutError("Test-Loader wurde nicht freigegeben")

        return fake_model

    provider = BirdNETModelProvider(loader=loader)

    # Fordert das Modell aus einem zweiten Thread an, während der erste es noch lädt.
    def second_request():
        second_request_started.set()
        return provider.get_model()

    # Act: Zwei Threads greifen auf den Provider zu.
    with ThreadPoolExecutor(max_workers=2) as executor:
        first_future = executor.submit(provider.get_model)

        assert first_load_started.wait(timeout=5)

        second_future = executor.submit(second_request)

        assert second_request_started.wait(timeout=5)

        try:
            # Gibt dem zweiten Thread Gelegenheit,
            # ebenfalls in den Loader zu gelangen.
            second_load_started.wait(timeout=0.5)
        finally:
            release_loading.set()

        first_model = first_future.result(timeout=5)
        second_model = second_future.result(timeout=5)

    # Assert
    assert first_model is fake_model
    assert second_model is fake_model

    # Trotz zweier Threads nur ein Ladevorgang!
    assert call_count == 1
