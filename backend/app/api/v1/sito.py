"""Presentation site: GET /sito/statistiche, the public visit numbers shown on
the homepage (aggregates only, read from Umami via a read-only share link)."""
from fastapi import APIRouter, HTTPException, Response

from app.core import site_stats

router = APIRouter(prefix="/sito", tags=["sito"])


@router.get("/statistiche")
def public_site_stats(response: Response):
    """404 when not configured, 503 when Umami cannot be reached and nothing
    is cached yet. Sync on purpose: FastAPI runs it in the threadpool."""
    if not site_stats.is_configured():
        raise HTTPException(status_code=404, detail="Statistiche pubbliche non attive")
    try:
        data = site_stats.public_stats()
    except site_stats.StatsUnavailable:
        raise HTTPException(status_code=503, detail="Statistiche momentaneamente non disponibili")
    response.headers["Cache-Control"] = "public, max-age=300"
    return data
