from fastapi import APIRouter


router = APIRouter(tags=["Status"])


@router.get("/health")
def health():
    return {"status": "ok"}
