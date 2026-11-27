# Definiert die Eingaberegeln für Aufnahmezeit und Ort beim Upload und beim Bearbeiten.

from typing import Annotated

from pydantic import AwareDatetime, BaseModel, BeforeValidator, ConfigDict, StringConstraints


# Prüft vor der Datumsumwandlung, ob die Eingabe Datum und Uhrzeit als Text enthält.
def require_calendar_timestamp(value: object) -> str:
    # Pydantic akzeptiert sonst auch Unix-Sekunden mit implizitem UTC-Versatz.
    if not isinstance(value, str) or not ("T" in value or " " in value):
        raise ValueError("Datum, Uhrzeit und UTC-Versatz angeben")
    return value


# Upload und spätere Bearbeitung verwenden dieselben Regeln für Aufnahmezeit und Ortsangabe.
RecordedAt = Annotated[AwareDatetime, BeforeValidator(require_calendar_timestamp)]
Location = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)]


# Bei einem PATCH darf der Client auch nur eines der beiden Felder senden.
# Validiert Änderungen an Aufnahmezeit und Ort für eine vorhandene Aufnahme.
class RecordingContextPatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    recorded_at: RecordedAt | None = None
    location: Location | None = None
