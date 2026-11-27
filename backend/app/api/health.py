# Stellt die Erreichbarkeitsprüfung des Backends bereit.

from fastapi import APIRouter


router = APIRouter(tags=["Status"])


# Bestätigt dem aufrufenden Client, dass die API erreichbar ist.
@router.get("/health")
def health():
    return {"status": "ok"}
