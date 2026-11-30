# Architecture

**Analysis Date:** 2026-11-30

## Pattern

Monolithic SaaS: one FastAPI process serves a JSON API under `/api/v1` and the Flutter web build (SPA fallback to `index.html`). Thin client, server-authoritative calculations.

## Layers

**API (`backend/app/api/v1/`)**
- `__init__.py`: all core Pydantic schemas (`extra="forbid"`) + auth, surveys, estimate, advisor, legal endpoints; contract documented in the module docstring.
- `admin.py` (`/admin`, `require_admin`, every call audited in `admin_audit_log`), `documents.py` (cadastral docs + floor plan CAD), `cened.py` (CENED exports).

**Domain (`backend/app/core/`)**
- `energy/` – simplified UNI/TS 11300 seasonal balance → score, class A4…G, improvements with cost/incentives/payback (`engine.py`, `inputs.py` = `BuildingInputs`, `climate.py`).
- `cened/` – sheet + XML export; `catasto/visura.py` – PDF parsing (never extracts owners).
- `planimetria/` – raster → OpenCV walls/rooms → DXF/OBJ, optional vision LLM.
- `advisor.py` – LLM consultant; `security.py`, `crypto.py`, `rate_limit.py`, `config.py`.

**Persistence (`backend/app/models/database.py`)** – SQLAlchemy models (users, surveys, survey_documents, photo_analyses, admin_audit_log), `init_db()`.

**Client (`frontend/lib/`)**
- `main.dart` → `AuthGate` (inside `ProviderScope`) → `LoginPage` or `SurveyListPage`; wizard `OnboardingPage` pushed on top.
- State: Riverpod; wizard state in `features/onboarding/survey_provider.dart` (`SurveyNotifier`).
- Transport: `services/api_client.dart`, `services/admin_api.dart`; wire DTOs `models/survey.dart`, `models/catasto.dart`.

## Data flow (survey save)

1. Wizard edits `SurveyNotifier` state → `toWire()` builds the JSON (`windowType` split into `window_frame`/`window_glass`).
2. `POST/PUT /api/v1/surveys` validated by Pydantic (unknown keys → 422).
3. Server runs `app/core/energy` on every create/update and stores `energy_score`/`estimated_class`/`energy_result`/climate zone.
4. Client renders `energy_result`; `frontend/lib/core/scoring.dart` only maps score → class letter.

## Key invariants

- Energy numbers are computed only server-side; clients sending them get 422.
- Wording: always "stima preliminare/indicativa", never an APE.
- Surveys are owner-scoped (others' → 404), even for admins on normal routes.
- Document content always read via `document_content_response()` / `decrypt_document()`.
- LLM never produces numbers the user sees: engine output is re-attached server-side.

## Entry points

- `backend/main.py` (`main:app`, lifespan runs `init_db()` unless `SKIP_INIT_DB=1`, 16 MB body limit)
- `frontend/lib/main.dart`
- `python -m app.esempi --email … --password …` (demo data loader)

---
*Architecture analysis: 2026-11-30*
