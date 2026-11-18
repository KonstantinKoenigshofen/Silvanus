from typing import Annotated

from pydantic import AwareDatetime, BaseModel, BeforeValidator, ConfigDict, StringConstraints


def require_calendar_timestamp(value: object) -> str:
    # Pydantic akzeptiert sonst auch Unix-Sekunden mit implizitem UTC-Versatz.
    if not isinstance(value, str) or not ("T" in value or " " in value):
        raise ValueError("Datum, Uhrzeit und UTC-Versatz angeben")
    return value


RecordedAt = Annotated[AwareDatetime, BeforeValidator(require_calendar_timestamp)]
Location = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=200)]


class RecordingContextPatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    recorded_at: RecordedAt | None = None
    location: Location | None = None
