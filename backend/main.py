import html
import os
import re
from contextlib import asynccontextmanager
from datetime import datetime
from pathlib import Path

import uvicorn
from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse
from sqlalchemy import text

from app.core import site_stats
from app.core.config import settings
from app.api.v1 import router as api_v1_router
from app.models.database import Base, engine

# Additive schema migrations (no Alembic yet — see P2-B1). Idempotent.
_ADDITIVE_MIGRATIONS = (
    "ALTER TABLE users ADD COLUMN IF NOT EXISTS password_hash VARCHAR(255)",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS title VARCHAR(255)",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS client_name VARCHAR(255)",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS notes TEXT",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS photos JSON",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS additional_photos JSON",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS building JSON",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS energy_result JSON",
    "ALTER TABLE surveys ADD COLUMN IF NOT EXISTS cadastral JSON",
    "ALTER TABLE users ADD COLUMN IF NOT EXISTS terms_version VARCHAR(32)",
    "ALTER TABLE users ADD COLUMN IF NOT EXISTS terms_accepted_at TIMESTAMP",
    "ALTER TABLE survey_documents ADD COLUMN IF NOT EXISTS cad JSON",
)

# Max request body: 14 photos × ~1 MB data-URL + JSON fields.
MAX_BODY_BYTES = 16 * 1024 * 1024

# Presentation site + built Flutter web app (the Docker image copies them
# here). When present the API also serves them: site on "/", app on "/app/",
# so web + API share one origin (no CORS).
STATIC_DIR = Path(os.environ.get("STATIC_DIR", Path(__file__).parent / "static"))


def init_db():
    """Create missing tables and apply additive schema migrations.

    Uses the shared engine from app.models.database — never a second engine.
    Fails fast on error so a broken DB cannot silently produce a zombie API.
    """
    Base.metadata.create_all(bind=engine)
    with engine.begin() as conn:
        for statement in _ADDITIVE_MIGRATIONS:
            conn.execute(text(statement))
    print("Database tables created successfully")


@asynccontextmanager
async def lifespan(_app: FastAPI):
    # Runs under `python main.py` and `uvicorn main:app` alike (Docker/PaaS).
    if os.environ.get("SKIP_INIT_DB") != "1":
        init_db()
    yield


# Create main FastAPI application
app = FastAPI(
    title="Pre-APE API",
    description="API for Pre-APE - Preliminary Energy Performance Assessment",
    version="1.1.0",
    docs_url="/docs",
    redoc_url="/redoc",
    lifespan=lifespan,
)

# CORS: default list already contains the production origin
# (https://preape.cheic2.it, see app.core.config); set CORS_ORIGINS as a JSON
# env var to override it without touching the code.
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.CORS_ORIGINS,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


class _BodyTooLarge(HTTPException):
    """Raised while the body streams in; FastAPI lets HTTPException through its
    body parsing (any other error would become a 400)."""

    def __init__(self):
        super().__init__(status_code=413, detail="Request body too large")


class LimitBodySizeMiddleware:
    """413 for bodies over MAX_BODY_BYTES.

    Checks Content-Length up front and also counts the streamed bytes, so a
    chunked upload (no Content-Length) cannot slip past the limit.
    """

    def __init__(self, app, max_bytes: int):
        self.app = app
        self.max_bytes = max_bytes

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        too_large = JSONResponse({"detail": "Request body too large"}, status_code=413)
        for name, value in scope.get("headers", []):
            if name == b"content-length":
                if value.isdigit() and int(value) > self.max_bytes:
                    return await too_large(scope, receive, send)
                break

        received = 0
        response_started = False

        async def limited_receive():
            nonlocal received
            message = await receive()
            if message["type"] == "http.request":
                received += len(message.get("body", b""))
                if received > self.max_bytes:
                    raise _BodyTooLarge()
            return message

        async def tracking_send(message):
            nonlocal response_started
            if message["type"] == "http.response.start":
                response_started = True
            await send(message)

        try:
            await self.app(scope, limited_receive, tracking_send)
        except _BodyTooLarge:
            if not response_started:
                await too_large(scope, receive, send)


app.add_middleware(LimitBodySizeMiddleware, max_bytes=MAX_BODY_BYTES)


# Include API v1 router
app.include_router(api_v1_router)


@app.get("/api")
async def api_info():
    return JSONResponse({
        "app": "Pre-APE API",
        "version": "1.1.0",
        "status": "running",
    })


@app.api_route("/health", methods=["GET", "HEAD"])
async def health_check():
    return JSONResponse({
        "status": "healthy",
        "timestamp": datetime.utcnow().isoformat()
    })


def _render_site_index(raw: str, contact_email: str) -> str:
    """Fill the contact box of the presentation page, or drop it when no
    SITE_CONTACT_EMAIL is configured (no placeholder ever reaches visitors)."""
    if contact_email:
        safe = html.escape(contact_email, quote=True)
        return raw.replace("{{SITE_CONTACT_EMAIL}}", safe)
    return re.sub(r"<!--contatto-->.*?<!--/contatto-->", "", raw, flags=re.S)


def _render_site_page(raw: str, cfg) -> str:
    """Any page of the presentation site: contact box, visit statistics and
    Search Console tag. Without statistics the <!--statistiche--> parts (link
    to /privacy) go away and no third request is made by the page."""
    page = _render_site_index(raw, cfg.SITE_CONTACT_EMAIL)
    head = []
    if cfg.GOOGLE_SITE_VERIFICATION:
        code = html.escape(cfg.GOOGLE_SITE_VERIFICATION, quote=True)
        head.append(f'<meta name="google-site-verification" content="{code}">')
    if _site_stats_enabled(cfg):
        src = html.escape(cfg.UMAMI_SCRIPT_URL, quote=True)
        site_id = html.escape(cfg.UMAMI_WEBSITE_ID, quote=True)
        head.append(
            f'<script defer src="{src}" data-website-id="{site_id}"'
            ' data-do-not-track="true" data-exclude-hash="true"></script>'
        )
    else:
        page = re.sub(r"<!--statistiche-->.*?<!--/statistiche-->", "", page, flags=re.S)
    if not (_site_stats_enabled(cfg) and site_stats.is_configured(cfg)):
        # public visit numbers ("Il sito in numeri") and their privacy note
        page = re.sub(r"<!--numeri-pubblici-->.*?<!--/numeri-pubblici-->", "", page, flags=re.S)
    if head:
        page = page.replace("</head>", "  " + "\n  ".join(head) + "\n</head>", 1)
    return page


def _site_stats_enabled(cfg) -> bool:
    return bool(cfg.UMAMI_SCRIPT_URL and cfg.UMAMI_WEBSITE_ID and cfg.SITE_CONTACT_EMAIL)


def _static_file(root: Path, rel: str) -> Path | None:
    """File under ``root`` for the URL path ``rel``, never outside it."""
    if not rel:
        return None
    candidate = (root / rel).resolve()
    if candidate.is_file() and root.resolve() in candidate.parents:
        return candidate
    return None


# Layout of STATIC_DIR (Docker image):
#   index.html, site.css, img/ …  presentation site (repo dir `site/`) on "/"
#   app/                          Flutter web build (--base-href /app/)
_APP_DIR = STATIC_DIR / "app"
_NO_CACHE = {"Cache-Control": "no-cache"}

if (STATIC_DIR / "index.html").is_file() or (_APP_DIR / "index.html").is_file():
    _site_index = STATIC_DIR / "index.html"
    _site_404 = STATIC_DIR / "404.html"
    _app_index = _APP_DIR / "index.html"
    # Site pages rendered once at startup, by URL path without ".html".
    # /privacy describes the visit statistics: it exists only when they are on.
    _site_pages = {
        p.stem: _render_site_page(p.read_text(encoding="utf-8"), settings)
        for p in STATIC_DIR.glob("*.html")
        if p.stem != "404" and (p.stem != "privacy" or _site_stats_enabled(settings))
    }
    _site_html = _site_pages.get("index")

    # HEAD too: uptime monitors and link checkers probe with it (was 405).
    @app.api_route("/{full_path:path}", methods=["GET", "HEAD"], include_in_schema=False)
    async def web(full_path: str):
        """Presentation site on "/", Flutter app (SPA) under "/app/".

        Every response is no-cache: Flutter web file names carry no content
        hash (main.dart.js, assets/…), so without it a browser may keep
        running the old bundle after a deploy. no-cache still allows 304.
        """
        if full_path.startswith(("api/", "docs", "redoc", "openapi.json")):
            return JSONResponse({"detail": "Not Found"}, status_code=404)
        if full_path == "app":
            return RedirectResponse("/app/", status_code=308)
        if full_path.startswith("app/"):
            found = _static_file(_APP_DIR, full_path[len("app/"):])
            if found:
                return FileResponse(found, headers=_NO_CACHE)
            if _app_index.is_file():
                return FileResponse(_app_index, headers=_NO_CACHE)
            return JSONResponse({"detail": "Not Found"}, status_code=404)
        if full_path in ("", "index.html"):
            if _site_html is not None:
                return HTMLResponse(_site_html, headers=_NO_CACHE)
            return RedirectResponse("/app/", status_code=307)
        # clean URLs for the site pages: /chi-sono -> chi-sono.html
        page = _site_pages.get(full_path.rstrip("/").removesuffix(".html"))
        if page is not None:
            return HTMLResponse(page, headers=_NO_CACHE)
        found = _static_file(STATIC_DIR, full_path)
        if found and found.suffix != ".html":
            return FileResponse(found, headers=_NO_CACHE)
        if _site_404.is_file():
            return FileResponse(_site_404, status_code=404, headers=_NO_CACHE)
        return JSONResponse({"detail": "Not Found"}, status_code=404)
else:
    @app.get("/")
    async def root():
        return await api_info()


def main():
    uvicorn.run(
        app,
        host="0.0.0.0",
        port=int(os.environ.get("PORT", "7031")),
        reload=settings.DEBUG,
        access_log=True
    )

if __name__ == "__main__":
    main()
