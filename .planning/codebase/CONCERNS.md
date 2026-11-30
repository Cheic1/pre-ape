# Codebase Concerns

**Analysis Date:** 2026-11-30

## Tech Debt

**No migration tool:**
- Issue: schema evolves via `create_all` + `_ADDITIVE_MIGRATIONS` (`backend/app/models/database.py`).
- Impact: only additive changes are safe; renames/drops/type changes need manual SQL on prod.
- Fix approach: introduce Alembic before the first non-additive change.

**Photos inline in Postgres:**
- Issue: photos stored as data-URLs in survey JSON (≤1M chars each, up to 14 per survey).
- Impact: heavy rows, slow full fetches (mitigated: `GET /surveys` omits photos), DB backup size.
- Fix approach: object storage (S3-compatible) with references in the row.

**Large single modules:**
- `backend/app/core/energy/engine.py` (~990 lines), `backend/app/api/v1/__init__.py` (~900 lines, all schemas + core routes), `frontend/lib/features/onboarding/step6_results.dart` (~790 lines).
- Impact: harder reviews, merge conflicts. Split when touching them substantially.

**Unwired AI vision:**
- `backend/app/services/ai_vision_service.py` and `analyze_generator_photo` (TODO at `backend/app/api/v1/__init__.py:884`) are stubs (`asyncio.sleep`).

**Stale files:**
- `frontend/backend/`, `nav.sh`, parts of `README.md` (Google OAuth/Drive, `/pre-ape/` base href), `SAAS_PLAN.md`, `DEPLOY_PLAN.md`. Risk: agents reading them as current.

## Known Limitations

- Rate limit on `/auth/*` is in-memory per process (`backend/app/core/rate_limit.py`): ineffective with multiple workers/replicas.
- Energy estimate is a simplified UNI/TS 11300 model: must stay labelled "stima preliminare/indicativa", never presented as an APE.
- Floor plan → CAD works on clean scans; noisy SISTER plans may yield missing walls (422 when none found). No DWG output.
- LLM features depend on a self-hosted OpenAI-compatible endpoint (freellmapi); quality varies by model.

## Security / Privacy

- `DOCUMENTS_ENCRYPTION_KEY` loss = all cadastral documents unrecoverable. Back it up with the DB.
- Admin endpoints can read/edit any survey; audited in `admin_audit_log` (keep it that way for every new admin route).
- Legal text changes require bumping `LEGAL_VERSION` (forces re-acceptance).

## Fragile Areas

- Survey wire contract: Pydantic `extra="forbid"` + `SurveyNotifier.toWire` must stay in sync; an extra key from the client = 422 on save.
- `windowType` "<frame> <glass>" split/join between client and wire.
- CENED XML export (`backend/app/core/cened/xml_export.py`): validated against XSD/DTD in tests, but real-world import in CENED is only checked manually.
- Flutter web E2E: canvas rendering makes automated UI tests brittle.

## Process

- GitHub Actions workflow exists but verification is effectively done with local Docker test runs.
- Full backend suite ~3 min (PBKDF2 600k); run targeted tests while iterating.

---
*Concerns audit: 2026-11-30*
