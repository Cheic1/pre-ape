"""Pre-APE API v1 Router.

=============================================================================
 MINIMAL API CONTRACT (single source of truth: GET /openapi.json)
 Consumed by the Flutter client (P1-A3: lib/services/api_client.dart).
=============================================================================

Authentication
  POST /api/v1/auth/register  {email, password(>=8), name?, accept_terms: true}
      -> 201 {access_token, token_type: "bearer", user_id, email, name, is_admin,
              terms_accepted}  (409 if email taken; 422 if accept_terms missing/false)
      accept_terms = accepts Termini d'uso + DPA and acknowledges the privacy
      notice; the server stores users.terms_version (= LEGAL_VERSION) + timestamp.
  POST /api/v1/auth/login     {email, password}
      -> 200 {access_token, token_type: "bearer", user_id, email, name, is_admin,
              terms_accepted}  (401 if wrong)
      terms_accepted is false when the user accepted an older LEGAL_VERSION (or
      never): the app shows a blocking dialog; the API itself does not block.
  POST /api/v1/auth/accept-terms  (auth) -> 200 {terms_accepted: true, version}
  Every /surveys and /photo-analyses call requires the header:
      Authorization: Bearer <access_token>
  The scheme is matched strictly (uppercase `Bearer`): `Token x`, `bearer x`
  and scheme-less headers -> 401.
  Missing/invalid/expired token -> 401 + WWW-Authenticate: Bearer.
  /auth/* is rate limited: AUTH_RATE_LIMIT_PER_MINUTE per client IP per 60 s -> 429.

Resource: Survey (JSON)
  {id: uuid, title?, client_name?, notes?, address?, latitude?, longitude?,
   square_meters?, avg_height?, climate_zone?, wall_thickness?, window_frame?,
   window_glass?, heating_type?, generator_type?, generator_power_kw?,
   generator_year?, building?: BuildingInputs, photos?: {slot: data-URL},
   additional_photos?: [data-URL], estimated_class?, energy_score?,
   energy_result?: EnergyResult, status: "draft" | "completed" | "exported",
   created_at: datetime, updated_at: datetime}
  `building` holds every input of the energy model (app.core.energy.inputs,
  extra="forbid"); the flat wall_/window_/heating_/generator_ columns are the
  first MVP's inputs, still read as a fallback for old surveys.
  estimated_class / energy_score / energy_result / climate_zone are computed by
  the server on every create/update (app.core.energy): sending the first three
  to POST/PUT /surveys -> 422 (input models use extra="forbid").
  Photos are data:image/(jpeg|png|webp);base64 URLs, capped per photo and count.

Energy estimate (DM 26/06/2015 classification, UNI/TS 11300 simplified)
  POST /api/v1/estimate  {building?, square_meters?, avg_height?, address?,
                          latitude?, longitude?}  -> 200 EnergyResult (live preview)
  GET  /api/v1/climate/comuni?q=mil           -> 200 [{comune, provincia, zona, gradi_giorno…}]
  GET  /api/v1/climate/resolve?comune=&provincia=&address=&lat=&lon= -> 200 comune | 404

Dictation (app.core.dettatura: rules + optional OpenAI-compatible LLM)
  POST /api/v1/dettatura {text, use_ai?} -> 200 {building, survey, campi[{campo, etichetta,
       valore, testo, fonte}], fonte, avvisi[]}  (a proposal: nothing is saved)
  GET  /api/v1/foto-ai/status -> {enabled}
  POST /api/v1/foto-ai {foto[{data_url, etichetta?}] (1..6)} -> same shape + osservazioni[]
       503 no vision LLM, 502 LLM error (app.core.foto_ai)

LLM consultant on the improvements (app.core.advisor, OpenAI-compatible LLM such
as freellmapi; env LLM_BASE_URL / LLM_MODEL / LLM_API_KEY, empty = disabled)
  GET  /api/v1/advisor/status -> 200 {enabled, modello}
  POST /api/v1/advisor  (same body as /estimate) -> 200 {sintesi, raccomandazioni[{rif,
       titolo, motivazione, priorita, classe, investimento_eur, incentivo_eur,
       investimento_netto_eur, risparmio_annuo_eur, tempo_ritorno_anni,
       tempo_ritorno_netto_anni, flusso_cassa_cumulato}], avvertenze, nota, modello}
       503 not configured, 502 LLM error. Numbers always come from the engine.

Endpoints (path ids are UUIDs -> 422 when malformed, per-field validation)
  GET    /api/v1/surveys                     -> 200 [SurveySummary] (caller's, newest first)
  POST   /api/v1/surveys                     -> 201 Survey (stored with user_id = caller)
  GET    /api/v1/surveys/{id}                -> 200 Survey | 404
  PUT    /api/v1/surveys/{id}                -> 200 Survey | 404
  DELETE /api/v1/surveys/{id}                -> 204 | 404
  GET    /api/v1/surveys/{id}/results        -> 200 results | 404
  GET    /api/v1/surveys/{id}/photo-analyses -> 200 [PhotoAnalysis] | 404
  POST   /api/v1/photo-analyses              -> 201 | 404 (target survey must be owned)
  GET    /api/v1/surveys/{id}/cened-sheet    -> 200 CenedSheet | 404 (app.api.v1.cened)
  GET    /api/v1/surveys/{id}/cened-xml?format=2.0|1.2
                                             -> 200 application/zip (attachment
                                                preape_<id8>_cened20.zip / _cened12.zip,
                                                one XML entry with the same stem)
                                                | 404 | 422 other formats

Scheda CENED (app.core.cened.sheet): survey data ordered like the CENED+2.0
screens, for copying into the software (no importable XML).
  {survey_id, generated_at, disclaimer, sections: [{key, title, rows: [
     {label, value: str|null, cened_field: "elemento@attributo"|null,
      status: "ok" | "stimato" | "da_rilevare"}]}]}
  section keys in order: edificio, subalterni, strutture_opache, serramenti,
  impianti, documenti. "stimato" = engine default (energy_result.assunzioni) or
  derived suggestion; "da_rilevare" = missing (value null).

XML CENED (app.core.cened.xml_export): the survey as a file to *try* in
CENED+2.0, served zipped because CENED only imports .zip archives:
format=1.2 -> "File -> Importa file XML 1.2", format=2.0 -> "File -> Importa
file XML". format=2.0 -> calcolo.xml with datiInput
only (valid against calcolo.xsd; no valoriIntermedi/datiOutput/hash/licenza,
which only the CENED engine produces, so CENED's verificaValidita rejects it);
format=1.2 -> legacy CENED+ 1.2 "dati" file (DTD 1.0.5) that CENED converts and
signs with its own engine (Trasforma12In20Service): this is the route that can
pass CENED's import check (needs at least the comune/ISTAT code). A leading XML comment says "stima preliminare" and lists the
default values used and the data left to enter in CENED.

Cadastral documents (app/api/v1/documents.py; owner only, others -> 404)
  POST   /api/v1/surveys/{id}/documents
         {kind: "visura"|"planimetria"|"mappa"|"altro", filename (1..255), content_base64}
                                             -> 201 DocumentMeta | 404 | 409 (>10 docs)
                                                | 413 (>10 MB) | 415 (not PDF/JPEG/PNG
                                                by magic bytes) | 422 (bad base64)
         DocumentMeta: {id, survey_id, kind, filename, mime_type, size_bytes,
                        uploaded_by: {id, email, name}?, extracted?: [CadastralUnit],
                        created_at}; extracted = visura PDF parser output (owners'
                        names are never extracted), null for other documents.
  GET    /api/v1/surveys/{id}/documents      -> 200 [DocumentMeta] (oldest first) | 404
  GET    /api/v1/documents/{doc_id}/content  -> 200 raw bytes (attachment) | 404
  DELETE /api/v1/documents/{doc_id}          -> 204 | 404
  Deleting a survey deletes its documents (FK ON DELETE CASCADE).
  Content is encrypted at rest (AES-256-GCM, app.core.crypto, key
  DOCUMENTS_ENCRYPTION_KEY); size_bytes is the plaintext size. An
  undecryptable row answers 500 (logged, no content).
Legal documents (app.legal, Markdown in backend/app/legal/*.md, no auth)
  GET /api/v1/legal/{doc}   doc in privacy | termini | dpa (else 422)
      -> 200 {doc, title, version, markdown, complete: bool}
  {{PLACEHOLDER}}s are filled from the LEGAL_* settings; unfilled ones render as
  "[da completare: NAME]" and complete=false (the app shows a "bozza" banner).

Authorization / IDOR (P1-A1 AC-3)
  Every survey read/update/delete filters on user_id: a survey belonging to
  another user answers 404 (no existence oracle), never 200. Creation always
  stamps user_id with the authenticated caller.

Admin (app/api/v1/admin.py; admin = email in ADMIN_EMAILS, `is_admin` in the
login/register response). 401 without token, 403 for non-admins. Every call
except GET /admin/audit writes an admin_audit_log row (same transaction).
  GET    /api/v1/admin/users                    -> 200 [AdminUser] (by email, with counts)
  GET    /api/v1/admin/users/{id}/surveys       -> 200 [SurveySummary] | 404
  DELETE /api/v1/admin/users/{id}?confirm_email= -> 204 | 404 | 409 self | 422 mismatch
  GET    /api/v1/admin/surveys/{id}             -> 200 Survey | 404 (any owner)
  PUT    /api/v1/admin/surveys/{id}             -> 200 Survey (SurveyUpdate, re-estimated)
  DELETE /api/v1/admin/surveys/{id}             -> 204 | 404
  GET    /api/v1/admin/surveys/{id}/documents   -> 200 [DocumentMeta] | 404
  GET    /api/v1/admin/documents/{id}/content   -> 200 bytes | 404
  DELETE /api/v1/admin/documents/{id}           -> 204 | 404
  GET    /api/v1/admin/surveys/{id}/cened-sheet -> 200 CenedSheet | 404 (any owner)
  GET    /api/v1/admin/surveys/{id}/cened-xml?format=2.0|1.2 -> 200 .zip | 404
  GET    /api/v1/admin/audit?limit=100&offset=0 -> 200 [AuditEntry] (newest first)
  The normal /surveys endpoints stay owner-only for admins too.

Errors: FastAPI default shape {"detail": ...} — 422 validation, 401 auth,
404 not found OR not owned, 409 duplicate email, 429 rate limited.
"""
from fastapi import APIRouter, HTTPException, Depends, status, BackgroundTasks, Request
from fastapi.security import OAuth2PasswordBearer
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from typing import List, Literal, Optional, Dict, Any
from uuid import UUID
import uuid
import asyncio
import logging
from datetime import datetime
from pydantic import BaseModel, ConfigDict, Field, field_validator

from app.core import advisor, energy
from app.core.catasto import CadastralUnit, MAX_CADASTRAL_UNITS
from app.core.energy import BuildingInputs, climate
from app.core.config import settings
from app.core.rate_limit import auth_rate_limiter, client_ip
from app import legal
from app.core.security import (
    create_access_token,
    decode_token,
    dummy_verify_async,
    hash_password_async,
    verify_password_async,
)
from app.models.database import User, Survey, PhotoAnalysis

# Create router
router = APIRouter(prefix="/api/v1")

# Configure logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

# Bearer scheme for Swagger "Authorize" and OpenAPI (manual 401 below so the
# WWW-Authenticate header is always present per RFC 6750).
# Extraction is deliberately strict (M2 contract): only the exact uppercase
# `Bearer ` prefix is accepted — FastAPI's default matches the scheme
# case-insensitively, which would let `bearer x` through; `Token x`,
# `bearer x`, `BEARER x` and scheme-less headers must all answer 401.
class _StrictBearerScheme(OAuth2PasswordBearer):
    async def __call__(self, request: Request) -> Optional[str]:
        authorization = request.headers.get("Authorization")
        if not authorization or not authorization.startswith("Bearer "):
            return None  # auto_error=False -> get_current_user raises the 401
        _, _, param = authorization.partition(" ")
        return param or None


oauth2_scheme = _StrictBearerScheme(tokenUrl="/api/v1/auth/login", auto_error=False)

# Database dependency
def get_db():
    from app.models.database import SessionLocal
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()

# Helper functions
def create_or_get_user(db: Session, user_info: Dict[str, Any]):
    email = user_info["email"]
    existing_user = db.query(User).filter(User.email == email).first()

    if existing_user:
        existing_user.name = user_info["name"]
        existing_user.picture = user_info.get("picture", existing_user.picture)
        existing_user.last_login = datetime.utcnow()
        db.commit()
        return existing_user

    new_user = User(
        id=uuid.uuid4(),
        email=email,
        name=user_info["name"],
        picture=user_info.get("picture", ""),
        google_id=user_info.get("sub")
    )
    db.add(new_user)
    db.commit()
    db.refresh(new_user)
    return new_user

# ---------------------------------------------------------------------------
# Auth schemas & dependencies (P1-A1: JWT + ownership)
# ---------------------------------------------------------------------------
class RegisterRequest(BaseModel):
    email: str = Field(min_length=5, max_length=255, examples=["user@example.com"])
    password: str = Field(min_length=8, max_length=128, examples=["S3cure-Pass!"])
    name: Optional[str] = Field(default=None, max_length=255)
    # Accettazione di Termini d'uso + Accordo sul trattamento dei dati (DPA) e
    # presa visione dell'Informativa privacy (versione app.legal.LEGAL_VERSION).
    accept_terms: bool

    @field_validator("accept_terms")
    @classmethod
    def _must_accept(cls, value: bool) -> bool:
        if value is not True:
            raise ValueError("terms must be accepted")
        return value

class LoginRequest(BaseModel):
    email: str = Field(min_length=5, max_length=255)
    password: str = Field(min_length=1, max_length=128)

class TokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    user_id: UUID
    email: str
    name: str
    is_admin: bool = False
    # False when the user has not accepted the current LEGAL_VERSION: the app
    # asks for acceptance (POST /auth/accept-terms); the server does not block.
    terms_accepted: bool = False

class AcceptTermsResponse(BaseModel):
    terms_accepted: bool
    version: str

class LegalDocument(BaseModel):
    doc: str
    title: str
    version: str
    markdown: str
    complete: bool

_unauthorized = HTTPException(
    status_code=status.HTTP_401_UNAUTHORIZED,
    detail="Sessione scaduta: accedi di nuovo",
    headers={"WWW-Authenticate": "Bearer"},
)

def rate_limit_auth(request: Request) -> None:
    """In-memory sliding-window rate limit for /auth/* (per client IP).

    Key source is proxy-aware (M1): ``CF-Connecting-IP`` only behind a loopback
    proxy (cloudflared), otherwise the socket peer — see app.core.rate_limit.
    """
    key = f"auth:{client_ip(request)}"
    if not auth_rate_limiter.allow(key):
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Troppi tentativi: riprova tra un minuto",
            headers={"Retry-After": "60"},
        )

def get_current_user(
    token: Optional[str] = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
) -> User:
    """Resolve the JWT bearer token to an existing user (401 otherwise)."""
    if not token:
        raise _unauthorized
    try:
        user_id = decode_token(token)
    except Exception:  # invalid signature, expired, malformed sub...
        raise _unauthorized
    user = db.query(User).filter(User.id == user_id).first()
    if user is None:
        raise _unauthorized
    return user

def terms_accepted(user: User) -> bool:
    return user.terms_version == legal.LEGAL_VERSION

def _token_response(user: User) -> TokenResponse:
    return TokenResponse(
        access_token=create_access_token(user.id),
        user_id=user.id,
        email=user.email,
        name=user.name,
        is_admin=is_admin(user),
        terms_accepted=terms_accepted(user),
    )

def is_admin(user: User) -> bool:
    """Admin = email listed in settings.ADMIN_EMAILS (no UI to grant the role)."""
    return bool(user.email) and user.email.lower() in settings.admin_emails


# API Schemas
# Photo limits (MVP: photos travel inline as data-URLs and are stored in the
# survey row). The client already downsizes to ~1600px / JPEG q0.82 (~500 KB).
MAX_PHOTO_DATA_URL_CHARS = 1_000_000  # ~730 KB decoded
MAX_PHOTO_SLOTS = 8
MAX_ADDITIONAL_PHOTOS = 6
_ALLOWED_PHOTO_PREFIXES = (
    "data:image/jpeg;base64,",
    "data:image/png;base64,",
    "data:image/webp;base64,",
)


def _check_photo(value: str) -> str:
    if not isinstance(value, str) or not value.startswith(_ALLOWED_PHOTO_PREFIXES):
        raise ValueError("photo must be a data:image/(jpeg|png|webp);base64 URL")
    if len(value) > MAX_PHOTO_DATA_URL_CHARS:
        raise ValueError("photo too large")
    return value


SurveyStatus = Literal["draft", "completed", "exported"]


class SurveyBase(BaseModel):
    title: Optional[str] = Field(default=None, max_length=255)
    client_name: Optional[str] = Field(default=None, max_length=255)
    notes: Optional[str] = Field(default=None, max_length=10_000)
    address: Optional[str] = Field(default=None, max_length=512)
    latitude: Optional[float] = Field(default=None, ge=-90, le=90)
    longitude: Optional[float] = Field(default=None, ge=-180, le=180)
    square_meters: Optional[float] = Field(default=None, ge=0, le=100_000)
    avg_height: Optional[float] = Field(default=None, ge=0, le=100)
    climate_zone: Optional[str] = Field(default=None, max_length=10)
    wall_thickness: Optional[str] = Field(default=None, max_length=20)
    window_frame: Optional[str] = Field(default=None, max_length=20)
    window_glass: Optional[str] = Field(default=None, max_length=20)
    heating_type: Optional[str] = Field(default=None, max_length=50)
    generator_type: Optional[str] = Field(default=None, max_length=50)
    generator_power_kw: Optional[float] = Field(default=None, ge=0)
    generator_year: Optional[int] = Field(default=None, ge=1900, le=2100)
    building: Optional[BuildingInputs] = Field(
        default=None,
        description="Dati dell'edificio. In PUT il blocco va mandato completo: sostituisce "
                    "quello salvato e i campi omessi tornano vuoti (valori tipici nella stima).")
    cadastral: Optional[List[CadastralUnit]] = Field(default=None, max_length=MAX_CADASTRAL_UNITS)
    photos: Optional[Dict[str, str]] = None
    additional_photos: Optional[List[str]] = None
    status: Optional[SurveyStatus] = None


class _SurveyInput(SurveyBase):
    """Input create/update: self-describing contract — unknown keys are
    rejected with 422 instead of being silently dropped, in particular the
    computed fields ``estimated_class`` / ``energy_score`` (read-only, M1)."""
    model_config = ConfigDict(extra="forbid")

    @field_validator("photos")
    @classmethod
    def _validate_photos(cls, value):
        if value is None:
            return value
        if len(value) > MAX_PHOTO_SLOTS:
            raise ValueError(f"at most {MAX_PHOTO_SLOTS} photo slots")
        for slot, photo in value.items():
            if not slot or len(slot) > 40:
                raise ValueError("photo slot label must be 1-40 chars")
            _check_photo(photo)
        return value

    @field_validator("additional_photos")
    @classmethod
    def _validate_additional(cls, value):
        if value is None:
            return value
        if len(value) > MAX_ADDITIONAL_PHOTOS:
            raise ValueError(f"at most {MAX_ADDITIONAL_PHOTOS} additional photos")
        for photo in value:
            _check_photo(photo)
        return value


class SurveyCreate(_SurveyInput):
    pass


class SurveyUpdate(_SurveyInput):
    pass


class SurveyResponse(SurveyBase):
    id: UUID
    estimated_class: Optional[str] = None
    energy_score: Optional[float] = None
    energy_result: Optional[Dict[str, Any]] = None
    status: str
    created_at: datetime
    updated_at: datetime

    model_config = ConfigDict(from_attributes=True)


class SurveySummary(BaseModel):
    """Lightweight row for GET /surveys (no photo payloads)."""
    id: UUID
    title: Optional[str] = None
    client_name: Optional[str] = None
    address: Optional[str] = None
    square_meters: Optional[float] = None
    estimated_class: Optional[str] = None
    energy_score: Optional[float] = None
    status: str
    photo_count: int = 0
    comune: Optional[str] = None
    created_at: datetime
    updated_at: datetime


class EstimateRequest(BaseModel):
    """Body of POST /estimate: the energy-relevant subset of a survey."""
    model_config = ConfigDict(extra="forbid")

    building: Optional[BuildingInputs] = None
    square_meters: Optional[float] = Field(default=None, ge=0, le=100_000)
    avg_height: Optional[float] = Field(default=None, ge=0, le=100)
    address: Optional[str] = Field(default=None, max_length=512)
    latitude: Optional[float] = Field(default=None, ge=-90, le=90)
    longitude: Optional[float] = Field(default=None, ge=-180, le=180)


def _photo_count(survey: Survey) -> int:
    return len(survey.photos or {}) + len(survey.additional_photos or [])


def _comune_name(survey: Survey) -> Optional[str]:
    comune = ((survey.energy_result or {}).get("clima") or {}).get("comune")
    return comune.get("comune") if isinstance(comune, dict) else None


def _building_of(survey: Survey) -> BuildingInputs:
    try:
        return BuildingInputs.model_validate(survey.building or {})
    except ValueError:  # stored by an older schema: ignore what no longer validates
        logger.warning("Survey %s: building inputs no longer valid, using defaults", survey.id)
        return BuildingInputs()


def _heated_catasto_mq(survey: Survey) -> Optional[float]:
    """Superficie catastale delle unità climatizzate (per la superficie utile
    quando il tecnico non l'ha rilevata)."""
    from app.core.cened.xml_export import _is_heated, _parse_units

    total = sum(u.superficie_mq or 0 for u in _parse_units(survey.cadastral) if _is_heated(u))
    return total or None


def _apply_score(survey: Survey) -> None:
    """Server-side energy estimate (app.core.energy), stored with the survey."""
    building = _building_of(survey)
    if not building.comune:
        # comune dalla prima unità catastale, se il tecnico l'ha scritto solo lì
        from app.core.cened.xml_export import _parse_units

        unit = next((u for u in _parse_units(survey.cadastral) if u.comune), None)
        if unit is not None:
            building = building.model_copy(
                update={"comune": unit.comune, "provincia": building.provincia or unit.provincia})
    result = energy.compute(
        building,
        catasto_mq=_heated_catasto_mq(survey),
        square_meters=survey.square_meters,
        avg_height=survey.avg_height,
        address=survey.address,
        latitude=survey.latitude,
        longitude=survey.longitude,
        legacy={
            "wall_thickness": survey.wall_thickness,
            "window_frame": survey.window_frame,
            "window_glass": survey.window_glass,
            "heating_type": survey.heating_type,
            "generator_type": survey.generator_type,
            "generator_year": survey.generator_year,
        },
    )
    survey.energy_result = result
    survey.energy_score = result["punteggio"]
    survey.estimated_class = result["classe"]
    survey.climate_zone = result["clima"]["zona"]

class PhotoAnalysisBase(BaseModel):
    survey_id: UUID
    photo_type: str
    file_path: str
    raw_response: Optional[Dict[str, Any]] = None
    extracted_brand: Optional[str] = None
    extracted_model: Optional[str] = None
    extracted_power_kw: Optional[float] = None
    extracted_year: Optional[int] = None
    quality_score: Optional[float] = None
    is_readable: Optional[bool] = None

class PhotoAnalysisCreate(PhotoAnalysisBase):
    pass

class PhotoAnalysisResponse(PhotoAnalysisBase):
    id: UUID
    created_at: datetime

    model_config = ConfigDict(from_attributes=True)

# ---------------------------------------------------------------------------
# Auth endpoints (rate limited)
# ---------------------------------------------------------------------------
@router.post(
    "/auth/register",
    response_model=TokenResponse,
    status_code=status.HTTP_201_CREATED,
    responses={429: {"description": "Rate limit exceeded"}},
)
async def register(
    payload: RegisterRequest,
    db: Session = Depends(get_db),
    _rate_limit: None = Depends(rate_limit_auth),
):
    email = payload.email.strip().lower()
    if "@" not in email or email.startswith("@") or email.endswith("@"):
        raise HTTPException(status_code=422, detail="Email non valida")

    existing = db.query(User).filter(User.email == email).first()
    if existing is not None:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Esiste già un account con questa email")

    user = User(
        id=uuid.uuid4(),
        email=email,
        name=(payload.name or email.split("@", 1)[0])[:255],
        password_hash=await hash_password_async(payload.password),
        terms_version=legal.LEGAL_VERSION,
        terms_accepted_at=datetime.utcnow(),
    )
    db.add(user)
    try:
        db.commit()
    except IntegrityError:
        # unique email race with a concurrent register
        db.rollback()
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Esiste già un account con questa email")
    db.refresh(user)
    logger.info(f"Registered user {user.id}")
    return _token_response(user)

@router.post(
    "/auth/login",
    response_model=TokenResponse,
    responses={429: {"description": "Rate limit exceeded"}},
)
async def login(
    payload: LoginRequest,
    db: Session = Depends(get_db),
    _rate_limit: None = Depends(rate_limit_auth),
):
    email = payload.email.strip().lower()
    user = db.query(User).filter(User.email == email).first()
    stored_hash = user.password_hash if user is not None else None
    if stored_hash:
        # PBKDF2 (600k) runs in a worker thread: never block the event loop (M1)
        password_ok = await verify_password_async(payload.password, stored_hash)
    else:
        # equal PBKDF2 cost for unknown accounts -> no timing-based enumeration
        await dummy_verify_async(payload.password)
        password_ok = False
    # uniform message: no user enumeration
    if not password_ok:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Email o password non corretti",
            headers={"WWW-Authenticate": "Bearer"},
        )
    user.last_login = datetime.utcnow()
    db.commit()
    return _token_response(user)

@router.post("/auth/accept-terms", response_model=AcceptTermsResponse)
async def accept_terms(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Record acceptance of the current Termini d'uso + DPA (LEGAL_VERSION)."""
    current_user.terms_version = legal.LEGAL_VERSION
    current_user.terms_accepted_at = datetime.utcnow()
    db.commit()
    return AcceptTermsResponse(terms_accepted=True, version=legal.LEGAL_VERSION)

# ---------------------------------------------------------------------------
# Legal documents (public, no auth)
# ---------------------------------------------------------------------------
@router.get("/legal/{doc}", response_model=LegalDocument)
async def get_legal_document(doc: Literal["privacy", "termini", "dpa"]):
    rendered = legal.render(doc, legal.placeholder_values(settings))
    if rendered is None:  # unreachable with the Literal, kept defensive
        raise HTTPException(status_code=404, detail="Documento non trovato")
    return rendered

# API Endpoints (all require Authorization: Bearer <JWT>)
@router.post("/surveys", response_model=SurveyResponse, status_code=status.HTTP_201_CREATED)
async def create_survey(
    survey: SurveyCreate,
    background_tasks: BackgroundTasks,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    db_survey = Survey(
        id=uuid.uuid4(),
        user_id=current_user.id,
        **survey.model_dump(exclude_unset=True, exclude_none=True),
    )
    _apply_score(db_survey)
    db.add(db_survey)
    db.commit()
    db.refresh(db_survey)

    # Background task for AI analysis
    if survey.generator_type:
        background_tasks.add_task(analyze_generator_photo, db_survey.id)

    logger.info(f"Created survey with ID: {db_survey.id} for user {current_user.id}")
    return db_survey

@router.get("/surveys", response_model=List[SurveySummary])
async def list_surveys(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Caller's surveys, most recently updated first (no photo payloads)."""
    surveys = (
        db.query(Survey)
        .filter(Survey.user_id == current_user.id)
        .order_by(Survey.updated_at.desc())
        .all()
    )
    return [
        SurveySummary(
            id=s.id,
            title=s.title,
            client_name=s.client_name,
            address=s.address,
            square_meters=s.square_meters,
            estimated_class=s.estimated_class,
            energy_score=s.energy_score,
            status=s.status or "draft",
            photo_count=_photo_count(s),
            comune=_comune_name(s),
            created_at=s.created_at,
            updated_at=s.updated_at,
        )
        for s in surveys
    ]

@router.get("/surveys/{survey_id}", response_model=SurveyResponse)
async def get_survey(
    survey_id: UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    survey = db.query(Survey).filter(
        Survey.id == survey_id,
        Survey.user_id == current_user.id,
    ).first()
    if not survey:
        raise HTTPException(status_code=404, detail="Sopralluogo non trovato")
    return survey

@router.put("/surveys/{survey_id}", response_model=SurveyResponse)
async def update_survey(
    survey_id: UUID,
    survey_update: SurveyUpdate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    """Aggiorna i campi inviati. I blocchi ``building`` e ``cadastral`` si
    sostituiscono interi: per cambiare un solo dato rimanda il blocco completo."""
    survey = db.query(Survey).filter(
        Survey.id == survey_id,
        Survey.user_id == current_user.id,
    ).first()
    if not survey:
        raise HTTPException(status_code=404, detail="Sopralluogo non trovato")

    update_data = survey_update.model_dump(exclude_unset=True)
    for key, value in update_data.items():
        if key == "status" and value is None:
            continue  # status is NOT NULL in practice: null means "unchanged"
        setattr(survey, key, value)

    _apply_score(survey)
    survey.updated_at = datetime.utcnow()
    db.commit()
    db.refresh(survey)
    return survey

@router.delete("/surveys/{survey_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_survey(
    survey_id: UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    survey = db.query(Survey).filter(
        Survey.id == survey_id,
        Survey.user_id == current_user.id,
    ).first()
    if not survey:
        raise HTTPException(status_code=404, detail="Sopralluogo non trovato")

    db.query(PhotoAnalysis).filter(PhotoAnalysis.survey_id == survey.id).delete()
    db.delete(survey)
    db.commit()
    return None

@router.post("/photo-analyses", response_model=PhotoAnalysisResponse, status_code=status.HTTP_201_CREATED)
async def create_photo_analysis(
    analysis: PhotoAnalysisCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    # Ownership check on the target survey closes the IDOR on this sub-resource
    survey = db.query(Survey).filter(
        Survey.id == analysis.survey_id,
        Survey.user_id == current_user.id,
    ).first()
    if not survey:
        raise HTTPException(status_code=404, detail="Sopralluogo non trovato")

    db_analysis = PhotoAnalysis(
        id=uuid.uuid4(),
        **analysis.model_dump(),
    )
    db.add(db_analysis)
    db.commit()
    db.refresh(db_analysis)

    logger.info(f"Created photo analysis with ID: {db_analysis.id}")
    return db_analysis

@router.get("/surveys/{survey_id}/photo-analyses", response_model=List[PhotoAnalysisResponse])
async def get_survey_photo_analyses(
    survey_id: UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    survey = db.query(Survey).filter(
        Survey.id == survey_id,
        Survey.user_id == current_user.id,
    ).first()
    if not survey:
        raise HTTPException(status_code=404, detail="Sopralluogo non trovato")

    photo_analyses = db.query(PhotoAnalysis).filter(
        PhotoAnalysis.survey_id == survey_id
    ).all()
    return photo_analyses

@router.get("/surveys/{survey_id}/results")
async def get_survey_results(
    survey_id: UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db)
):
    survey = db.query(Survey).filter(
        Survey.id == survey_id,
        Survey.user_id == current_user.id,
    ).first()
    if not survey:
        raise HTTPException(status_code=404, detail="Sopralluogo non trovato")

    # Calculate final results
    results = {
        "survey_id": str(survey.id),
        "estimated_class": survey.estimated_class,
        "energy_score": survey.energy_score,
        "final_score": survey.energy_score or 0.0,
        "geo_location": {
            "address": survey.address,
            "latitude": survey.latitude,
            "longitude": survey.longitude
        },
        "building_data": {
            "square_meters": survey.square_meters,
            "avg_height": survey.avg_height,
            "wall_thickness": survey.wall_thickness,
            "window_frame": survey.window_frame,
            "window_glass": survey.window_glass
        },
        "systems": {
            "heating_type": survey.heating_type,
            "generator_type": survey.generator_type,
            "generator_power_kw": survey.generator_power_kw,
            "generator_year": survey.generator_year
        },
        "energy_result": survey.energy_result,
        "photo_count": _photo_count(survey),
        "status": survey.status,
        "created_at": survey.created_at,
        "updated_at": survey.updated_at
    }

    return results

@router.post("/estimate")
async def estimate(
    payload: EstimateRequest,
    current_user: User = Depends(get_current_user),
) -> Dict[str, Any]:
    """Live estimate for the wizard (nothing is stored)."""
    return energy.compute(
        payload.building,
        square_meters=payload.square_meters,
        avg_height=payload.avg_height,
        address=payload.address,
        latitude=payload.latitude,
        longitude=payload.longitude,
    )


@router.get("/advisor/status")
async def advisor_status(current_user: User = Depends(get_current_user)) -> Dict[str, Any]:
    """Whether the LLM consultant is configured (the app hides its button otherwise)."""
    return {"enabled": advisor.is_enabled(),
            "modello": settings.LLM_MODEL if advisor.is_enabled() else None}


@router.post("/advisor")
def run_advisor(
    payload: EstimateRequest,
    current_user: User = Depends(get_current_user),
) -> Dict[str, Any]:
    """LLM consultant on the improvements (same body as /estimate, nothing stored).

    503 when LLM_BASE_URL/LLM_MODEL are unset, 502 when the LLM fails. Sync
    endpoint on purpose: FastAPI runs it in the threadpool while the HTTP call
    to the LLM blocks.
    """
    try:
        return advisor.run(
            payload.building,
            square_meters=payload.square_meters,
            avg_height=payload.avg_height,
            address=payload.address,
            latitude=payload.latitude,
            longitude=payload.longitude,
        )
    except advisor.AdvisorDisabled:
        raise HTTPException(status_code=503, detail="Agente consulente non configurato")
    except advisor.AdvisorError as exc:
        logger.warning("Advisor failed: %s", exc)
        raise HTTPException(status_code=502, detail=f"Agente consulente non disponibile: {exc}")


@router.get("/climate/comuni")
async def search_comuni(
    q: str,
    current_user: User = Depends(get_current_user),
) -> List[Dict[str, Any]]:
    """Autocomplete: comuni whose name starts with / contains ``q``."""
    return [c.as_dict() for c in climate.search(q[:80])]


@router.get("/climate/resolve")
async def resolve_comune(
    address: Optional[str] = None,
    comune: Optional[str] = None,
    provincia: Optional[str] = None,
    lat: Optional[float] = None,
    lon: Optional[float] = None,
    current_user: User = Depends(get_current_user),
) -> Dict[str, Any]:
    """Comune (and its climate data) for a geocoded address / coordinates."""
    found = climate.find(comune[:100], provincia) if comune else None
    if found is None:
        found = climate.resolve(address[:512] if address else None, lat, lon)
    if found is None:
        raise HTTPException(status_code=404, detail="Comune non individuato")
    return found.as_dict()


async def analyze_generator_photo(survey_id: str):
    logger.info(f"Starting AI analysis for survey {survey_id}")

    try:
        # TODO: Implement AI photo analysis
        # This would involve:
        # 1. Loading the photo file
        # 2. Sending to AI model (LLaVA via Ollama)
        # 3. Parsing the response
        # 4. Updating the survey with extracted data

        await asyncio.sleep(1)  # Simulate processing time

        logger.info(f"Completed AI analysis for survey {survey_id}")
    except Exception as e:
        logger.error(f"Error in AI analysis for survey {survey_id}: {str(e)}")


# Sub-routers (imported last: they depend on get_db / get_current_user above).
from app.api.v1 import account, admin, cened, dettatura, documents, foto_ai  # noqa: E402

router.include_router(documents.router)
router.include_router(admin.router)
router.include_router(cened.router)
router.include_router(account.router)
router.include_router(dettatura.router)
router.include_router(foto_ai.router)
