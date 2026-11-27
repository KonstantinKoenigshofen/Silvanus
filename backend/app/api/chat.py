# Definiert den HTTP-Vertrag für Chatfragen, Antworten und Fehler.

from collections.abc import Callable
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, field_validator

from app.services.agent.agent_protocol import (
    AgentDataChangedError,
    AgentLimitError,
    AgentModelError,
    AgentProtocolError,
    AgentTimeoutError,
)
from app.services.agent.agent_service import AgentService


# main.py bindet diesen Router in die App ein. Hier steht der HTTP-Vertrag für den Chat.
router = APIRouter(tags=["Chat"])
AgentServiceFactory = Callable[[], AgentService]


# Validiert den Text einer einzelnen Chatfrage an die HTTP-API.
class ChatRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    question: str = Field(strict=True, min_length=1, max_length=4000)

    # Weist Fragen zurück, die ausschließlich aus Leerzeichen bestehen.
    @field_validator("question")
    @classmethod
    def question_must_not_be_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("Die Frage darf nicht nur aus Leerzeichen bestehen.")
        return value


# Legt fest, wie eine zitierte Datenquelle in der HTTP-Antwort aussieht.
class ChatSource(BaseModel):
    model_config = ConfigDict(extra="forbid")

    source_id: str = Field(strict=True, min_length=1, max_length=200)
    kind: Literal["recording_list", "recording", "detection"]
    data: dict[str, Any]


# Bündelt für den Client Antworttext, zitierte Quellen und einen optionalen
# Vergleichshinweis.
class ChatResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    answer: str = Field(strict=True, min_length=1, max_length=12000)
    sources: list[ChatSource]
    comparison_note: str | None = None


# Überträgt einen maschinenlesbaren Fehlercode und die Meldung für den Client.
class ChatErrorDetail(BaseModel):
    code: str
    message: str


# Beschreibt die äußere Struktur einer strukturierten Chat-Fehlerantwort.
class ChatErrorResponse(BaseModel):
    detail: ChatErrorDetail


# Liest die Funktion zum Erstellen des Agenten aus dem Zustand der laufenden App.
async def get_agent_service_factory(request: Request) -> AgentServiceFactory | None:
    # Die Dependency liest nur die Factory. Erst die Route erzeugt den Dienst,
    # nachdem FastAPI den Request-Body vollständig validiert hat.
    return getattr(request.app.state, "agent_service_factory", None)


# Verpackt Fehlercode und Meldung in die HTTP-Fehlerantwort des Chats.
def _failure(status_code: int, code: str, message: str) -> HTTPException:
    return HTTPException(status_code=status_code, detail={"code": code, "message": message})


# Beantwortet eine Chatfrage mit dem Agenten und übersetzt dessen Fehler in HTTP-Antworten.
@router.post(
    "/chat",
    response_model=ChatResponse,
    response_model_exclude_unset=True,
    responses={
        code: {"model": ChatErrorResponse}
        for code in (409, 500, 502, 503, 504)
    },
)
async def ask_chat(
    payload: ChatRequest,
    factory: Annotated[AgentServiceFactory | None, Depends(get_agent_service_factory)],
) -> ChatResponse:
    if not callable(factory):
        raise _failure(503, "chat_not_configured", "Der Chat ist noch nicht eingerichtet.")
    try:
        service = factory()
    except ValueError as error:
        raise _failure(
            503, "chat_not_configured",
            "Der Chat ist noch nicht eingerichtet. Bitte die Gemini-Konfiguration im Backend prüfen.",
        ) from error
    except Exception as error:
        raise _failure(500, "chat_failed", "Die Frage konnte gerade nicht bearbeitet werden.") from error

    try:
        # Der Dienst liefert Text und Quellen. Pydantic prüft die Antwort, bevor FastAPI sie an Flutter sendet.
        response = await service.ask(payload.question)
        return ChatResponse.model_validate(response.to_dict())
    except AgentTimeoutError as error:
        raise _failure(504, "agent_timeout", "Die Beantwortung der Frage hat zu lange gedauert.") from error
    except AgentDataChangedError as error:
        raise _failure(
            409, "data_changed",
            "Der Datenbestand hat sich während der Frage geändert. Bitte stelle die Frage erneut.",
        ) from error
    except AgentModelError as error:
        raise _failure(502, "model_error", "Das Sprachmodell konnte die Frage gerade nicht bearbeiten.") from error
    except AgentProtocolError as error:
        raise _failure(
            502, "invalid_model_response",
            "Das Sprachmodell hat keine gültige Antwort mit überprüfbaren Quellen geliefert.",
        ) from error
    except AgentLimitError as error:
        raise _failure(
            502, "agent_limit",
            "Für diese Frage wurden zu viele Abfrageschritte benötigt. Bitte stelle sie gezielter.",
        ) from error
    except Exception as error:
        raise _failure(500, "chat_failed", "Die Frage konnte gerade nicht bearbeitet werden.") from error
