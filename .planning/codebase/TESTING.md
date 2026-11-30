# Testing Patterns

**Analysis Date:** 2026-11-30

## Frameworks

- Backend: `pytest==8.0.0`, `httpx` (FastAPI TestClient), `hypothesis` (property-based), `lxml` (CENED XSD/DTD validation), `fpdf2` (synthetic visura PDFs). ~270 test functions in `backend/tests/`.
- Frontend: `flutter_test` with `package:http/testing` `MockClient`. ~140 tests in `frontend/test/`.

## Running (everything in Docker, no SDKs on host)

```bash
# Postgres for backend tests (port 5433 = default DATABASE_URL)
docker run -d --name tmp_preape_pg -e POSTGRES_PASSWORD=postgres -e POSTGRES_DB=pre_ape \
  -p 127.0.0.1:5433:5432 postgres:16
docker run --rm --network host -v "$PWD/backend":/src -w /src python:3.11 \
  sh -c 'pip install -q -e ".[dev]" && python -m pytest tests/ -v'      # ~3 min (PBKDF2)
docker run --rm -v preape-pubcache:/pubcache -v "$PWD/frontend":/project -w /project \
  ghcr.io/cirruslabs/flutter:stable sh -c 'flutter pub get && flutter analyze && flutter test'
./verify.sh [flutter|backend|playwright]   # local gate
```

Run single tests while iterating (`pytest tests/test_x.py::Class::test -v`, `flutter test test/x_test.dart --plain-name "..."`); full suite only before a PR.

## Organization

- Backend: one file per area (`test_api.py`, `test_energy.py`, `test_admin.py`, `test_documents.py`, `test_cened_*.py`, `test_planimetria*.py`, `test_advisor.py`, `test_legal.py`, `test_esempi.py`, `test_bughunt_ai.py`); fixtures in `conftest.py`, synthetic floor plan in `planimetria_fixtures.py`.
- Frontend: one file per feature (`saas_flow_test.dart`, `wizard_steps_test.dart`, `scoring_test.dart`, `report_builder_test.dart`, `catasto_*_test.dart`, `admin_test.dart`, …).

## Patterns

- Backend tests hit a **real Postgres** (UUIDs need `uuid-ossp`), not mocks.
- External services faked locally: LLM via fake transport (`test_advisor.py`) or local fake server (`test_planimetria_llm.py`); no network in tests.
- Demo data validated against `SurveyCreate` (`test_esempi.py`).
- Bug-hunt suite: adversarial LLM, fuzz and property-based tests (`test_bughunt_ai.py`, process in `docs/BUGHUNT.md`).
- E2E (Playwright) against the real stack: Flutter web renders to canvas; enable semantics via `flt-semantics-placeholder`, then use roles; type into fields with click + `keyboard.type`.

## Verification for GSD phases

- A phase is verified by the relevant subset of the commands above plus manual UAT on the web app; long full-suite runs only once per phase.

---
*Testing analysis: 2026-11-30*
