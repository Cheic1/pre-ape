# Coding Conventions

**Analysis Date:** 2026-11-30

## Language of the code

- Identifiers mostly English; domain terms and user-facing text in **Italian** (UI, report, legal, error messages shown to users, `GUIDA_DEPLOY.md`). Comments and docstrings are mixed IT/EN.
- Agent docs (`AGENTS.md`, `CLAUDE.md`, `.planning/codebase/`) in English.

## Backend

- Pydantic v2 schemas with `extra="forbid"`: clients must not send unknown keys (incl. computed energy fields).
- Ownership: query by `user_id`, return 404 (not 403) for other users' resources.
- Errors via `HTTPException` with explicit status (401/403/404/409/413/422/503).
- Settings via `app.core.config` (pydantic-settings), never `os.environ` scattered.
- Schema changes without Alembic: add `ALTER TABLE … ADD COLUMN IF NOT EXISTS` to `_ADDITIVE_MIGRATIONS`; prefer JSON columns (`building` → `BuildingInputs`) for energy inputs.
- Admin actions write an `admin_audit_log` row in the same transaction.
- Sensitive data: documents encrypted at rest; visura parser never extracts owners; LLM payloads contain only technical data + comune.

## Frontend

- Riverpod providers for all state; `AuthGate` stays inside `ProviderScope`.
- `ApiClient` takes an injected `http.Client` (tests use `MockClient`); `UnauthorizedException` → `handleUnauthorized()`.
- Web-specific APIs behind conditional imports (`_stub.dart` / `_web.dart`).
- No business logic for the energy estimate on the client; only render `energy_result`.
- `flutter analyze` must be clean (`flutter_lints ^5.0.0`).

## Wording rule

- The result is a "stima preliminare/indicativa", never an APE.

## Git / release

- Feature branches → PR on `main`; `CHANGELOG.md` updated on releases (tags `v1.0.0`, 1.1.0 …).

---
*Convention analysis: 2026-11-30*
