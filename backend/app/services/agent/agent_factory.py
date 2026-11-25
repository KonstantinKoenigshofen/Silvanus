from pathlib import Path

from app.services.agent.agent_read_tools import AgentReadTools
from app.services.agent.agent_service import AgentService
from app.services.agent.gemini_model import GeminiModel


def create_agent_service(db_path: Path) -> AgentService:
    """Konfiguriert den Chat erst bei einer gültigen Anfrage."""
    return AgentService(
        model=GeminiModel.from_environment(),
        read_tools=AgentReadTools(db_path),
        timeout_seconds=90.0,
    )
