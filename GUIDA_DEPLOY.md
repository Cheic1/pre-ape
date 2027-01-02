# Guida: mettere online Pre-APE

Pre-APE è **un'unica immagine Docker** (`Dockerfile` alla radice) che contiene
l'app web Flutter **e** l'API FastAPI sullo stesso indirizzo. Le servono solo:

| Variabile | Cosa mettere |
|---|---|
| `DATABASE_URL` | stringa di connessione Postgres (`postgresql://utente:password@host/db`) |
| `SECRET_KEY` | stringa casuale lunga (firma dei login). Generala con `python3 -c "import secrets; print(secrets.token_urlsafe(48))"` |
| `APP_ENV` | `production` |
| `ADMIN_EMAILS` | (facoltativa) email degli amministratori separate da virgola, es. `io@studio.it,socio@studio.it`. Vuota = nessun admin |

| `DOCUMENTS_ENCRYPTION_KEY` | chiave di cifratura dei documenti catastali (32 byte in base64). Generala con `python -c "import os,base64;print(base64.urlsafe_b64encode(os.urandom(32)).decode())"` |

Senza `SECRET_KEY` e `DOCUMENTS_ENCRYPTION_KEY` valide l'app **si rifiuta di
partire** (protezione voluta).

**Chiave dei documenti: fanne una copia di sicurezza fuori dal server.** Visure,
planimetrie ed estratti di mappa sono salvati nel database cifrati (AES-256-GCM)
con `DOCUMENTS_ENCRYPTION_KEY`. Se la chiave va persa o cambiata, i documenti già
caricati **non si possono più aprire in alcun modo** (nemmeno ripristinando un
backup del database). Conservala in un gestore di password o su un supporto
separato, insieme ai backup del DB; su Render copiala dal pannello *Environment*
subito dopo il primo deploy.

**Amministratore.** Chi ha l'email in `ADMIN_EMAILS` vede il pannello
"Amministrazione" (utenti, sopralluoghi e documenti di tutti, eliminazione
utenti). L'account va prima registrato normalmente nell'app; dopo aver
cambiato la variabile riavvia l'app (`docker compose up -d`, o redeploy su
Render) e rifai il login. Ogni azione dell'admin resta nel "Registro accessi".

---

## Opzione A — Gratis nel cloud: Render + Neon (consigliata per il pilota)

Costo: **0 €**. Limite: dopo 15 minuti senza visite il server "dorme" e la
prima apertura impiega ~30–60 secondi.

1. **Database (Neon)**
   1. Registrati su <https://neon.tech> (piano Free).
   2. Crea un progetto, regione **Europe (Frankfurt)**.
   3. Copia la *connection string* (inizia con `postgresql://…?sslmode=require`).
2. **App (Render)**
   1. Registrati su <https://render.com> con il tuo account GitHub.
   2. *New → Blueprint* → scegli il repository `Cheic1/pre-ape`.
      Render legge `render.yaml`: servizio web Docker, piano Free, Francoforte,
      `SECRET_KEY` generata automaticamente.
   3. Quando chiede `DATABASE_URL`, incolla la stringa di Neon.
   4. Attendi la build (~10 minuti la prima volta, compila Flutter).
   5. Apri l'URL `https://pre-ape-xxxx.onrender.com` → schermata di login.
3. **(Facoltativo) Tenerlo sveglio**: su <https://uptimerobot.com> (free) crea
   un monitor HTTP verso `https://…onrender.com/health` ogni 5 minuti.
4. **(Facoltativo) Dominio tuo**: su Render *Settings → Custom Domains* →
   `app.tuodominio.it`, poi aggiungi il CNAME indicato su Cloudflare.

Alternative equivalenti con la stessa immagine: **Fly.io**, **Google Cloud Run**
(quote gratuite), **Railway** (~5 $/mese, nessun piano gratis stabile). Per il
database: **Supabase** al posto di Neon.

> **Lovable** non serve qui: genera app nuove da zero (React + Supabase), non
> ospita un progetto Flutter + FastAPI esistente.

## Opzione B — Il tuo server di casa (Docker Compose)

```bash
cp .env.example .env        # poi compila SECRET_KEY, POSTGRES_PASSWORD e DOCUMENTS_ENCRYPTION_KEY
docker compose up -d --build
```

- Sito di presentazione su `http://127.0.0.1:7032/`, app su `/app/`, API su
  `/api/v1`; il database **non** è esposto. Il pulsante «Accedi» del sito porta
  all'app. Per mostrare un'email di contatto sul sito imposta
  `SITE_CONTACT_EMAIL` nel `.env` (vuota = il riquadro contatti non compare).
- Statistiche del sito (Umami, facoltative): imposta `UMAMI_SCRIPT_URL` e
  `UMAMI_WEBSITE_ID`. Partono solo se c'è anche `SITE_CONTACT_EMAIL`, perché la
  pagina `/privacy` deve indicare un contatto. Contano visite, provenienza,
  campagne (`?utm_source=linkedin&utm_campaign=...`) e clic su «Accedi».
- Numeri delle visite sulla home (sezione «Il sito in numeri», facoltativa):
  in Umami apri il sito → Modifica → Condividi, crea un link di condivisione e
  metti il codice finale dell'indirizzo (`…/share/<codice>`) in `UMAMI_SHARE_ID`.
  Il server legge solo i totali degli ultimi 30 giorni (visitatori, pagine
  viste, clic su «Accedi», canali di provenienza) e li aggiorna ogni 15 minuti.
  Se il container app non raggiunge Umami all'indirizzo di `UMAMI_SCRIPT_URL`,
  imposta `UMAMI_API_URL` (es. `http://host.docker.internal:3000`).
- Google Search Console: aggiungi la proprietà «Prefisso URL», scegli «Tag HTML»
  e metti il codice in `GOOGLE_SITE_VERIFICATION`. La mappa è `/sitemap.xml`.
- Sopravvive ai riavvii (`restart: unless-stopped`); dati nel volume `pgdata`.
- Per pubblicarla su `https://preape.cheic2.it`: nel pannello **CTM** aggiungi
  il servizio `preape` → porta `7032`, host `localhost` (CTM crea il Proxy Host
  in Nginx Proxy Manager, il tunnel `home` fa il resto).
- **Backup** (da fare!): `docker compose exec db pg_dump -U preape pre_ape > backup.sql`
  e copia il file fuori dal server.

## Privacy, termini d'uso e accordo sul trattamento dei dati

L'app mostra tre documenti (menu account → "Privacy e termini", e nella
registrazione): informativa privacy, termini d'uso e accordo sul trattamento
dei dati (DPA, art. 28 GDPR). I testi sono in `backend/app/legal/*.md`; i tuoi
dati si inseriscono come variabili d'ambiente (nel `.env` per il server di
casa, in "Environment" su Render):

| Variabile | Cosa scrivere |
|---|---|
| `LEGAL_TITOLARE_NOME` | nome e cognome o ragione sociale di chi gestisce il servizio |
| `LEGAL_TITOLARE_INDIRIZZO` | sede / indirizzo |
| `LEGAL_TITOLARE_PIVA_CF` | partita IVA e/o codice fiscale |
| `LEGAL_TITOLARE_EMAIL_PRIVACY` | email per le richieste privacy (controllala!) |
| `LEGAL_SERVER_UBICAZIONE` | dove sono i server, es. `Italia` (o il Paese UE del VPS) |
| `LEGAL_FORO_COMPETENTE` | città del tribunale competente, es. `Milano` |
| `LEGAL_DATA_EFFICACIA` | data da cui valgono i documenti, es. `19/10/2026` |

Poi `docker compose up -d` (ricrea il container con le nuove variabili). Finché
ne manca anche una sola, nei testi compare `[da completare: …]` e l'app mostra
il banner **"Bozza da far verificare a un legale"**.

- **Fai rileggere i testi a un legale prima di aprire il servizio al pubblico.**
- Se cambi i testi in modo sostanziale, aggiorna `LEGAL_VERSION` in
  `backend/app/legal/__init__.py`: al login successivo ogni utente dovrà
  accettare di nuovo (chi rifiuta viene disconnesso).
- Se cambi hosting (es. un VPS) o aggiungi fornitori, aggiorna l'elenco dei
  sub-responsabili nei documenti e avvisa gli utenti (il DPA prevede 15 giorni).

## Quando arrivano clienti paganti

| Voce | Servizio | Costo indicativo |
|---|---|---|
| App | Render Starter / Railway | ~7 €/mese |
| Database con backup | Neon Launch / Supabase Pro | ~20–25 €/mese |
| Pagamenti | Stripe (abbonamenti) | % sulle transazioni |

**GDPR**: foto e indirizzi delle case sono dati personali → regioni UE
(Francoforte), informativa privacy, DPA con i fornitori.

## Aggiornare l'app

- Render: ogni push su `main` ridistribuisce da solo.
- Server di casa: `git pull && docker compose up -d --build`.
  Per una versione precisa: `git fetch --tags && git checkout v1.1.0 && docker compose up -d --build`.
  Prima di aggiornare conviene un backup: `docker compose exec db pg_dump -U preape pre_ape > backup-$(date +%F).sql`.

## Funzioni AI facoltative (consulente interventi e planimetria → CAD)

Due funzioni usano un modello AI con API compatibile OpenAI (es. freellmapi sul mini PC):
l'«Analisi consulente» degli interventi (serve un modello con *tool calling*) e la lettura
di scala, altezza e nomi dei vani dalla planimetria (serve un modello con *visione*).
Nel `.env`, accanto a `docker-compose.yml`:

```
LLM_BASE_URL=http://host.docker.internal:3001/v1   # freellmapi sull'host; deve finire con /v1
LLM_MODEL=<modello con visione e tool calling, non "auto">
LLM_API_KEY=<chiave unificata dal pannello freellmapi>
```

Poi `docker compose up -d`. Se le variabili restano vuote l'app funziona lo stesso: la scheda
«Analisi consulente» non compare e la planimetria usa solo il riconoscimento automatico.
Verifica: `curl -s http://127.0.0.1:7032/api/v1/advisor/status` deve rispondere `true`.

## Pratiche di esempio (demo)

Sei sopralluoghi di fantasia (Milano, Seriate, Monza, Bormio, Brescia, Pavia: dalla classe G
alla A4, uno in bozza con la planimetria di prova e il disegno CAD) su un account demo:

```
docker compose exec app python -m app.esempi --email demo@preape.it --password '<password lunga>'
```

Crea l'account se non esiste e salta le pratiche già presenti: si può rilanciare.
