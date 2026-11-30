# GSD (Get Shit Done) in Pre-APE

[GSD](https://github.com/gsd-build/get-shit-done) è un sistema di spec/planning
per Claude Code (e OpenCode, Hermes, Codex…): trasforma un'idea in
requisiti → roadmap a fasi → piani piccoli eseguiti da sub-agenti con contesto
pulito → verifica. Tutto lo stato vive in `.planning/` (file Markdown committati).

Versione fissata: **1.42.3** (pacchetto npm `get-shit-done-cc`).

## Installazione (una volta per macchina/clone)

Serve Node.js ≥ 18. Dalla radice del repo:

```bash
npx get-shit-done-cc@1.42.3 --claude --local     # Claude Code → .claude/
npx get-shit-done-cc@1.42.3 --opencode --local   # opzionale, OpenCode → .opencode/
```

`.claude/` e `.opencode/` sono in `.gitignore`: l'installer scrive percorsi
assoluti (node, cartella del repo) e cambia da macchina a macchina, quindi
ognuno lo installa da sé. Si committa solo `.planning/`.

Riavvia Claude Code dopo l'installazione e verifica con `/gsd:help`.

## Cosa c'è già in `.planning/`

- `config.json` – impostazioni pensate per **risparmiare token**:
  `model_profile: "budget"`, niente ricerca automatica (`research: false`),
  niente validazione Nyquist, massimo 2 agenti in parallelo, nessun tag git
  automatico (i tag di release restano manuali). Cambiabili con `/gsd:settings`.
- `codebase/` – mappa del codice esistente (STACK, INTEGRATIONS, ARCHITECTURE,
  STRUCTURE, CONVENTIONS, TESTING, CONCERNS), l'equivalente di
  `/gsd:map-codebase`. Rigenerarla solo dopo grossi cambiamenti
  (`/gsd:map-codebase` lancia 4 agenti: costa token).

## Primo utilizzo

1. `/gsd:new-project` – domande sull'obiettivo del prossimo ciclo; usa la
   mappa in `.planning/codebase/` e crea `PROJECT.md`, `REQUIREMENTS.md`,
   `ROADMAP.md`, `STATE.md`. Va fatto da Francesco: sono decisioni di prodotto.
2. Per ogni fase: `/gsd:discuss-phase N` → `/gsd:plan-phase N` →
   `/gsd:execute-phase N` → `/gsd:verify-work N`.
3. `/gsd:progress` per vedere a che punto si è, `/gsd:resume-work` in una nuova sessione.

Per lavori piccoli senza roadmap: `/gsd:quick "descrizione"` (piano + esecuzione
in un colpo) o `/gsd:fast`.

## Regole del progetto che restano valide

- `AGENTS.md` resta la fonte di verità su architettura e invarianti; GSD la
  legge tramite `CLAUDE.md`.
- Verifiche: test locali in Docker (comandi in `CLAUDE.md` e
  `.planning/codebase/TESTING.md`), suite completa solo una volta per fase.
- Pubblicare su `preape.cheic2.it` è un'azione di produzione: chiedere prima.
