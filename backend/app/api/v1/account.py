"""Profilo dello studio (intestazione del report) e «Segnala un problema».

* ``GET/PUT /me/studio`` – dati dello studio del tecnico (nome, titolo, albo,
  contatti, P.IVA, logo come data-URL) salvati in ``users.studio`` e usati
  dall'app per intestare il report per il cliente.
* ``POST /feedback`` – segnalazione dall'app (problema, idea, altro), salvata
  in ``feedback`` e scritta nel log; ``GET /admin/feedback`` le elenca.
"""
import logging
import uuid
from datetime import datetime, timedelta
from typing import Literal, Optional
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, ConfigDict, Field, field_validator
from sqlalchemy.orm import Session

from app.api.v1 import get_current_user, get_db
from app.models.database import Feedback, Survey, User

router = APIRouter()
logger = logging.getLogger(__name__)

MAX_LOGO_DATA_URL_CHARS = 400_000  # ~290 KB decodificati: un logo, non una foto
_LOGO_PREFIXES = ("data:image/png;base64,", "data:image/jpeg;base64,", "data:image/webp;base64,")
FEEDBACK_PER_DAY = 30


class StudioProfile(BaseModel):
    model_config = ConfigDict(extra="forbid")

    studio_nome: Optional[str] = Field(default=None, max_length=120)
    tecnico: Optional[str] = Field(default=None, max_length=120)  # es. "Geom. Mario Rossi"
    albo: Optional[str] = Field(default=None, max_length=160)  # es. "Collegio Geometri di Pavia n. 1234"
    indirizzo: Optional[str] = Field(default=None, max_length=255)
    telefono: Optional[str] = Field(default=None, max_length=40)
    email: Optional[str] = Field(default=None, max_length=255)
    piva: Optional[str] = Field(default=None, max_length=20)
    logo: Optional[str] = None

    @field_validator("studio_nome", "tecnico", "albo", "indirizzo", "telefono", "email", "piva")
    @classmethod
    def _strip(cls, value: Optional[str]) -> Optional[str]:
        value = (value or "").strip()
        return value or None

    @field_validator("logo")
    @classmethod
    def _check_logo(cls, value: Optional[str]) -> Optional[str]:
        if not value:
            return None
        if not value.startswith(_LOGO_PREFIXES):
            raise ValueError("logo must be a data:image/(png|jpeg|webp);base64 URL")
        if len(value) > MAX_LOGO_DATA_URL_CHARS:
            raise ValueError(f"logo too large (max {MAX_LOGO_DATA_URL_CHARS} chars)")
        return value


@router.get("/me/studio", response_model=StudioProfile)
async def get_studio(current_user: User = Depends(get_current_user)):
    try:
        return StudioProfile.model_validate(current_user.studio or {})
    except ValueError:  # dati salvati da una versione vecchia: si riparte puliti
        return StudioProfile()


@router.put("/me/studio", response_model=StudioProfile)
async def put_studio(
    payload: StudioProfile,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    current_user.studio = payload.model_dump(exclude_none=True)
    db.commit()
    return payload


class FeedbackCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    category: Literal["problema", "idea", "altro"] = "problema"
    message: str = Field(min_length=3, max_length=4000)
    context: Optional[str] = Field(default=None, max_length=200)
    survey_id: Optional[UUID] = None
    app_version: Optional[str] = Field(default=None, max_length=40)


class FeedbackResponse(BaseModel):
    id: UUID
    category: str
    message: str
    context: Optional[str] = None
    survey_id: Optional[UUID] = None
    app_version: Optional[str] = None
    created_at: datetime
    user_email: Optional[str] = None

    model_config = ConfigDict(from_attributes=True)


@router.post("/feedback", response_model=FeedbackResponse, status_code=status.HTTP_201_CREATED)
async def create_feedback(
    payload: FeedbackCreate,
    request: Request,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    since = datetime.utcnow() - timedelta(days=1)
    recent = (db.query(Feedback)
              .filter(Feedback.user_id == current_user.id, Feedback.created_at >= since)
              .count())
    if recent >= FEEDBACK_PER_DAY:
        raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                            detail="Troppe segnalazioni oggi: riprova domani")
    survey_id = payload.survey_id
    if survey_id is not None:
        owned = db.query(Survey.id).filter(
            Survey.id == survey_id, Survey.user_id == current_user.id).first()
        if owned is None:
            survey_id = None  # mai collegare la segnalazione a pratiche altrui
    message = payload.message.strip()
    if len(message) < 3:
        raise HTTPException(status_code=422, detail="message is empty")
    item = Feedback(
        id=uuid.uuid4(),
        user_id=current_user.id,
        survey_id=survey_id,
        category=payload.category,
        message=message,
        context=payload.context,
        app_version=payload.app_version,
        user_agent=(request.headers.get("user-agent") or "")[:300] or None,
    )
    db.add(item)
    db.commit()
    logger.info("feedback %s from user=%s context=%s", item.category, current_user.id, item.context)
    return FeedbackResponse(
        id=item.id, category=item.category, message=item.message, context=item.context,
        survey_id=item.survey_id, app_version=item.app_version, created_at=item.created_at,
        user_email=current_user.email,
    )
