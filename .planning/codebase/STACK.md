# Technology Stack

**Analysis Date:** 2026-11-30

## Languages

- **Python >=3.11** – backend API (`backend/`, ~60% of the code)
- **Dart >=3.3.0 <4.0.0** – Flutter client (`frontend/lib/`), web first, Android/iOS builds in CI

## Runtime

- Backend: `uvicorn main:app` (`backend/main.py`), port `$PORT` (default 7031 in the image)
- Frontend: Flutter web bundle served by the same FastAPI process from `STATIC_DIR=/app/static` (one origin, no CORS)
- Container: root `Dockerfile`, stage 1 `ghcr.io/cirruslabs/flutter` (`--base-href /`), stage 2 `python:3.11-slim`
- Database: PostgreSQL 16 (compose) / 15 (CI) / Neon (Render); needs `uuid-ossp`

## Frameworks and key libraries

Backend (`backend/pyproject.toml`, runtime deps mirrored in `backend/requirements.txt`):
- `fastapi==0.110.0`, `uvicorn[standard]==0.29.0`, `pydantic==2.7.1`, `pydantic-settings==2.3.4`
- `sqlalchemy==2.0.30` + `psycopg2-binary` (no Alembic; additive migrations in code)
- `python-jose` (JWT HS256), `cryptography` (AES-256-GCM for documents)
- `pypdf` (visura parsing), `pypdfium2` + `opencv-python-headless` + `numpy` + `pillow` (floor plan raster/CV), `ezdxf` (DXF export)
- Extras: `[dev]` pytest/httpx/hypothesis/lxml/fpdf2, `[ai]` for the unwired vision service, `[extras]` for future features

Frontend (`frontend/pubspec.yaml`):
- `flutter_riverpod ^2.5.1` (state), `http ^1.2.0` (API, `MockClient` in tests), `shared_preferences` (JWT), `url_launcher`, `web`
- Lints: `flutter_lints ^5.0.0`

## Configuration

- Backend settings: `backend/app/core/config.py` (pydantic-settings, env vars)
- Key env: `DATABASE_URL`, `SECRET_KEY`, `DOCUMENTS_ENCRYPTION_KEY`, `ADMIN_EMAILS`, `APP_ENV`, `LLM_BASE_URL`/`LLM_MODEL`/`LLM_API_KEY`, `LEGAL_*`, `SKIP_INIT_DB`
- Template: `.env.example`; compose stack `docker-compose.yml`; Render blueprint `render.yaml`
- Frontend: `--dart-define=API_BASE_URL=...` optional, otherwise page origin

## Tooling

- No Flutter SDK or Python deps on the host: everything runs in Docker (see `CLAUDE.md` commands, `verify.sh`)
- CI: `.github/workflows/build.yml` (flutter analyze+test, pytest on Postgres 15, Docker build, Pages deploy on `main`)

---
*Stack analysis: 2026-11-30*
