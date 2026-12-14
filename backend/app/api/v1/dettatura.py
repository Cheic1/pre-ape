"""Dettatura del sopralluogo: testo (dal microfono dell'app o scritto) → proposta
di campi da applicare al wizard. Vedi ``app.core.dettatura``."""
from __future__ import annotations

import asyncio
from typing import Any, Dict

from fastapi import APIRouter, Depends
from pydantic import BaseModel, ConfigDict, Field

from app.api.v1 import get_current_user
from app.core import dettatura
from app.models.database import User

router = APIRouter()


class DettaturaRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    text: str = Field(min_length=3, max_length=dettatura.MAX_TEXT)
    use_ai: bool = True


@router.post("/dettatura")
async def parse_dettatura(
    payload: DettaturaRequest,
    current_user: User = Depends(get_current_user),
) -> Dict[str, Any]:
    """Proposta di campi dal testo dettato. Non salva nulla: l'app mostra la
    proposta e il tecnico sceglie cosa applicare."""
    return await asyncio.to_thread(dettatura.propose, payload.text, use_ai=payload.use_ai)
