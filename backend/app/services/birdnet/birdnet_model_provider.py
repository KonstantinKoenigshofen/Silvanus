# Stellt eine bei Bedarf geladene BirdNET-Modellinstanz zur Wiederverwendung bereit.


from collections.abc import Callable
from threading import Lock
from typing import Any


# Sorgt dafür, dass parallele Zugriffe dieselbe geladene Modellinstanz verwenden.
class BirdNETModelProvider:
    # Merkt sich die Ladefunktion und richtet eine Sperre für gleichzeitige Modellzugriffe ein.
    def __init__(self, loader: Callable[[], Any]):
        self._loader = loader
        self._model = None
        self._lock = Lock()

    # Lädt das Modell beim ersten Zugriff und gibt danach dieselbe Instanz zurück.
    def get_model(self) -> Any:
        # 1. Schnelle Prüfung ohne Lock
        if self._model is None:

            # 2. Nur ein Thread darf gleichzeitig laden
            with self._lock:

                # Während dieser Thread auf die Sperre gewartet hat, könnte
                # ein anderer das Modell bereits vollständig geladen haben.
                if self._model is None:
                    self._model = self._loader()

        return self._model
