"""Compilazione del sopralluogo dalle foto (LLM con visione, opzionale)."""
from __future__ import annotations

import asyncio
import logging
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict, Field, field_validator

from app.api.v1 import get_current_user
from app.core import foto_ai
from app.models.database import User

logger = logging.getLogger(__name__)
router = APIRouter()

_ALLOWED = ("data:image/jpeg;base64,", "data:image/png;base64,", "data:image/webp;base64,")


class FotoIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    data_url: str = Field(max_length=1_400_000)
    etichetta: Optional[str] = Field(default=None, max_length=60)

    @field_validator("data_url")
    @classmethod
    def _image(cls, v: str) -> str:
        if not v.startswith(_ALLOWED):
            raise ValueError("serve un'immagine JPEG, PNG o WebP")
        return v


class FotoAiRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    foto: List[FotoIn] = Field(min_length=1, max_length=foto_ai.MAX_IMAGES)


@router.get("/foto-ai/status")
async def foto_ai_status(current_user: User = Depends(get_current_user)) -> Dict[str, Any]:
    return {"enabled": foto_ai.is_configured()}


@router.post("/foto-ai")
async def analyze_photos(
    payload: FotoAiRequest,
    current_user: User = Depends(get_current_user),
) -> Dict[str, Any]:
    """Proposta di campi dalle foto. Non salva nulla."""
    if not foto_ai.is_configured():
        raise HTTPException(status_code=503,
                            detail="Analisi delle foto non attiva: serve un modello AI con visione")
    images = [(f.etichetta or "foto", f.data_url) for f in payload.foto]
    try:
        return await asyncio.to_thread(foto_ai.analyze, images)
    except Exception as exc:  # rete o risposta illeggibile
        logger.warning("Foto AI non riuscita: %s", type(exc).__name__)
        raise HTTPException(status_code=502,
                            detail="Analisi delle foto non riuscita: riprova tra poco") from exc
