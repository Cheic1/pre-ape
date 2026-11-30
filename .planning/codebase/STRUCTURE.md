# Codebase Structure

**Analysis Date:** 2026-11-30

## Directory layout

```
pre-ape/
├── backend/                 # FastAPI API (run/test from here)
│   ├── main.py              # main:app, lifespan init_db, static serving
│   ├── app/
│   │   ├── api/v1/          # __init__.py (schemas+core routes), admin.py, documents.py, cened.py
│   │   ├── core/            # energy/, cened/, catasto/, planimetria/, advisor, security, crypto, config, rate_limit
│   │   ├── models/database.py  # SQLAlchemy models, engine, init_db, _ADDITIVE_MIGRATIONS
│   │   ├── data/            # comuni_climatici.csv
│   │   ├── esempi/          # demo surveys + sample floor plan (python -m app.esempi)
│   │   ├── legal/           # privacy/termini/dpa .md (Italian) + LEGAL_VERSION
│   │   └── services/        # ai_vision_service.py (not wired)
│   ├── scripts/build_climate_data.py
│   └── tests/               # pytest (needs real Postgres)
├── frontend/                # Flutter app
│   ├── lib/
│   │   ├── main.dart        # AuthGate
│   │   ├── core/            # scoring.dart, theme/, constants/, routing/
│   │   ├── features/        # admin, auth, legal, onboarding (wizard), planimetria, surveys, web, widgets
│   │   ├── models/          # survey.dart, catasto.dart (wire DTOs)
│   │   └── services/        # api_client.dart, admin_api.dart
│   ├── test/                # flutter test
│   └── assets/images/.gitkeep  # must stay (pubspec lists the dir)
├── docs/                    # BUGHUNT.md, openapi.snapshot.json, superpowers/
├── .planning/               # GSD project docs (this folder)
├── Dockerfile, docker-compose.yml, render.yaml, verify.sh
└── AGENTS.md / CLAUDE.md    # source of truth for agents
```

## Where to add things

- **New API endpoint**: core survey/auth → `backend/app/api/v1/__init__.py`; admin → `admin.py`; documents/CAD → `documents.py`; CENED → `cened.py`. Update `docs/openapi.snapshot.json` if the contract changes.
- **New survey field**: model (`BuildingInputs` for energy inputs, else SQLAlchemy column + `_ADDITIVE_MIGRATIONS`), Pydantic schemas, `frontend/lib/models/survey.dart`, `SurveyNotifier.loadFrom`/`toWire`.
- **Energy logic**: only `backend/app/core/energy/` + `backend/tests/test_energy.py`; class mapping change → also `frontend/lib/core/scoring.dart`.
- **Wizard UI**: `frontend/lib/features/onboarding/stepN_*.dart`, shared widgets in `wizard_widgets.dart`.
- **Web-only code**: conditional imports with `*_stub.dart` / `*_web.dart` pairs (see `features/web/`, `features/admin/admin_download*.dart`).

## Not to touch / ignore

- `frontend/backend/` (stale copy) and `nav.sh` paths pointing at it.
- `frontend/android|ios|web/` are generated (`flutter create ...`), not committed.
- `README.md`, `SAAS_PLAN.md`, `DEPLOY_PLAN.md`, `MACRO_TASKS.md` are partly stale; trust `AGENTS.md`.

## Naming

- Python: snake_case modules, Italian domain terms common (`planimetria`, `visura`, `esempi`, `interventi`).
- Dart: snake_case files, `*_page.dart` for routes, `*_provider.dart` for Riverpod state, `*_test.dart` tests.

---
*Structure analysis: 2026-11-30*
