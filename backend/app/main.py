# Erstellt die FastAPI-App, bindet Routen ein und steuert Start und Ende.

import os
from contextlib import asynccontextmanager

from fastapi import FastAPI

from app import config
from app.api.analysis import router as analysis_router
from app.api.chat import router as chat_router
from app.api.health import router as health_router
from app.api.recordings import router as recordings_router
from app.repositories.analysis_job_repository import recover_analysis_jobs
from app.repositories.recording_path_migration import migrate_recording_paths
from app.repositories.schema_migrations import migrate_database
from app.services.agent.agent_factory import create_agent_service
from app.services.backend_lock import backend_instance_lock
from app.services.birdnet.process_birdnet_service import ProcessBirdNETService
from app.services.recordings.recording_analysis_service import RecordingAnalysisService
from app.services.recordings.recording_deletion_service import recover_recording_deletions
from app.workers.analysis_queue import AnalysisQueue
from app.workers.analysis_worker import AnalysisWorker


# Verbindet BirdNET, Aufnahmeverwaltung und Worker zu der Queue, die lifespan beim Serverstart in Betrieb nimmt.
def create_analysis_queue() -> AnalysisQueue:
    """Isoliert die Inferenz; Status und Ergebnistransaktionen bleiben hier."""
    # Die Queue ruft den Worker auf. Der Worker sucht über den Analysedienst die
    # Audiodatei und lässt BirdNET in einem eigenen Prozess rechnen.
    birdnet_service = ProcessBirdNETService(
        timeout_seconds=float(os.environ.get("SILVANUS_ANALYSIS_TIMEOUT_SECONDS", "600")),
    )

    # Aufnahme-ID -> Audiodatei -> isolierte BirdNET-Inferenz
    analysis_service = RecordingAnalysisService(
        birdnet_service=birdnet_service,
        db_path=config.DB_PATH,
        upload_dir=config.UPLOAD_DIR,
    )

    # SQLite-Transaktionen werden niemals durch Prozessabbruch unterbrochen.
    worker = AnalysisWorker(
        analysis_service=analysis_service,
        db_path=config.DB_PATH,
    )

    return AnalysisQueue(
        worker=worker, cancel=birdnet_service.cancel, close=birdnet_service.close,
    )


# Steuert Start und Ende des Backends. Vor dem ersten Request stellt die Funktion den
# Datenbestand wieder her und startet die Queue. Beim Herunterfahren beendet sie den Worker.
@asynccontextmanager
async def lifespan(app: FastAPI):
    """Bereitet gespeicherte Aufträge vor und verwaltet den Worker."""
    analysis_queue = None
    with backend_instance_lock(
        config.DB_PATH,
        release_after=lambda: analysis_queue.shutdown_barrier if analysis_queue else None,
    ):
        # Vor der ersten HTTP-Anfrage bereitet FastAPI die Datenbank vor. Nur diese
        # Backend-Instanz darf unterbrochene Löschungen und Analyseaufträge bearbeiten.
        migrate_database(config.DB_PATH)
        migrate_recording_paths(config.DB_PATH, config.UPLOAD_DIR)
        recover_recording_deletions(config.DB_PATH, config.UPLOAD_DIR)
        queued_jobs = recover_analysis_jobs(config.DB_PATH)
        analysis_queue = create_analysis_queue()
        try:
            analysis_queue.start()
            # Über app.state erreichen alle Anfragen dieselbe Queue. Beim Neustart bekommt
            # sie die in SQLite wartenden Aufträge mit ihren ursprünglichen Kennungen zurück.
            app.state.analysis_queue = analysis_queue
            for job in queued_jobs:
                accepted = analysis_queue.submit(
                    job["recording_id"],
                    analysis_attempt_id=job["analysis_attempt_id"],
                )
                if not accepted:
                    raise RuntimeError("Gespeicherter Analyseauftrag konnte nicht eingereiht werden")
            # Hier ist der Start abgeschlossen. Während lifespan an yield pausiert, bedient
            # FastAPI die Routen. Beim Herunterfahren geht es im finally-Block weiter.
            yield
        finally:
            try:
                analysis_queue.stop()
            finally:
                app.state.analysis_queue = None


# Erstellt für eine Chatfrage den Agenten mit Zugriff auf die konfigurierte Datenbank.
def create_chat_agent_service():
    """Verwendet die aktuelle Datenbank und liest Gemini-Konfiguration erst bei Bedarf."""
    return create_agent_service(config.DB_PATH)


app = FastAPI(lifespan=lifespan, title="Silvanus API")
# Ohne Klammern wird die Funktion hinterlegt. Erst eine Chat-Anfrage ruft sie auf.
app.state.agent_service_factory = create_chat_agent_service

# include_router verbindet die Endpunkte aus app/api mit dieser FastAPI-Anwendung.
app.include_router(chat_router)
app.include_router(health_router)
app.include_router(recordings_router)
app.include_router(analysis_router)
