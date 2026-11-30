# External Integrations

**Analysis Date:** 2026-11-30

## Databases

- **PostgreSQL** – only datastore. Engine created at import from `DATABASE_URL` (`backend/app/models/database.py`), `postgres://` normalized, `pool_pre_ping`. Schema via `create_all` + `_ADDITIVE_MIGRATIONS` in `init_db()`.
- Photos stored inline as data-URLs in survey rows; cadastral documents stored encrypted (`survey_documents`).

## LLM (optional, OpenAI-compatible)

- `LLM_BASE_URL` (ends in `/v1`), `LLM_MODEL`, `LLM_API_KEY`; empty = feature disabled.
- Consultant: `backend/app/core/advisor.py` (`/chat/completions` with tool calling; tool `simula_scenario` runs the energy engine, server re-attaches numbers by `rif`). Sends only technical data + comune.
- Floor plan vision: `backend/app/core/planimetria/llm.py` (reads scale, wall height, room names; failure → CV-only fallback).
- Typical provider: self-hosted freellmapi.
- Unwired: `backend/app/services/ai_vision_service.py` (`[ai]` extra: openai, anthropic, ollama).

## CENED (Lombardy energy certification software)

- Export only, no API: `backend/app/core/cened/` builds the CENED sheet and XML (`calcolo.xml` 2.0 and CENED+ 1.2 `.zip`), endpoints in `backend/app/api/v1/cened.py` and admin twins in `admin.py`. Imported manually in CENED via File → «Importa file XML 1.2».

## Static data

- Climate data per comune: `backend/app/data/comuni_climatici.csv`, rebuilt by `backend/scripts/build_climate_data.py`.

## Hosting / delivery

- Home server: `docker-compose.yml` behind cloudflared tunnel + Nginx Proxy Manager at `preape.cheic2.it` (publishing = production action, ask first).
- Render free tier (`render.yaml`) + Neon Postgres.
- GitHub Pages for the web bundle (`--base-href /pre-ape/`).

## Auth providers

- None external: email+password (PBKDF2 600k) + JWT. Google OAuth/Drive mentioned in `README.md` is stale.

---
*Integration audit: 2026-11-30*
