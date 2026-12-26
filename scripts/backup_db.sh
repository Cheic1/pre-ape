#!/usr/bin/env bash
# Backup giornaliero del database Pre-APE (stack docker-compose.yml).
#
#   scripts/backup_db.sh            # dump + rotazione
#   BACKUP_DIR=/altro/percorso KEEP_DAYS=30 scripts/backup_db.sh
#
# - pg_dump in formato custom (-Fc, già compresso) dal container `db`,
#   scritto prima in un file .partial e rinominato solo se il dump riesce.
# - Rotazione: cancella i dump pre_ape_*.dump più vecchi di KEEP_DAYS giorni.
# - Copia DOCUMENTS_ENCRYPTION_KEY in $BACKUP_DIR/DOCUMENTS_ENCRYPTION_KEY.txt
#   (permessi 600): senza questa chiave i documenti catastali del dump sono
#   illeggibili. La chiave non viene mai stampata.
#
# Ripristino (in un database nuovo, poi puntare l'app a quello):
#   docker compose exec -T db createdb -U preape pre_ape_restore
#   docker compose exec -T db pg_restore -U preape -d pre_ape_restore --no-owner < FILE.dump
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-/DATA/AppData/backups/pre-ape}"
KEEP_DAYS="${KEEP_DAYS:-14}"

umask 077
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
cd "$REPO_DIR"

stamp="$(date +%Y%m%d_%H%M%S)"
out="$BACKUP_DIR/pre_ape_${stamp}.dump"

docker compose exec -T db pg_dump -U preape -d pre_ape -Fc > "$out.partial"
# Controllo di integrità: pg_restore deve saper leggere l'indice del dump.
docker compose exec -T db pg_restore --list < "$out.partial" > /dev/null
mv "$out.partial" "$out"

# Copia della chiave dei documenti (solo se cambiata), mai su stdout.
key_line="$(grep -E '^DOCUMENTS_ENCRYPTION_KEY=' .env || true)"
if [[ -n "$key_line" ]]; then
  key_file="$BACKUP_DIR/DOCUMENTS_ENCRYPTION_KEY.txt"
  if [[ ! -f "$key_file" ]] || ! grep -qxF "$key_line" "$key_file"; then
    [[ -f "$key_file" ]] && cp -p "$key_file" "$key_file.$stamp.old"
    printf '# Chiave AES dei documenti Pre-APE (da .env). Senza, i documenti nei dump sono illeggibili.\n%s\n' \
      "$key_line" > "$key_file"
    chmod 600 "$key_file"
  fi
fi

find "$BACKUP_DIR" -maxdepth 1 -name 'pre_ape_*.dump' -mtime +"$KEEP_DAYS" -delete
find "$BACKUP_DIR" -maxdepth 1 -name 'pre_ape_*.dump.partial' -mmin +60 -delete

echo "$(date -Is) backup ok: $out ($(du -h "$out" | cut -f1))"
