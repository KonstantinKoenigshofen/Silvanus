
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

                # 3. Erneut prüfen, ob das Modell fehlt
                if self._model is None:
                    self._model = self._loader()

        return self._model
