
from collections.abc import Callable
from threading import Lock
from typing import Any


class BirdNETModelProvider:
    def __init__(self, loader: Callable[[], Any]):
        self._loader = loader
        self._model = None
        self._lock = Lock()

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
