#!/usr/bin/env bash
# Back up or restore a self-hosted Postiz.
#
#   ./backup.sh                  back up now (install.sh schedules this nightly)
#   ./backup.sh restore FILE     replace ALL current data with a backup file
#   ./backup.sh list             show the backups on this server
#
# One file per backup, postiz-YYYYMMDD-HHMMSS.tar.gz, holding the database,
# your uploaded media and .env (so it contains secrets: keep it private).
# The scheduler's own data is not included: Postiz re-queues upcoming posts
# from the database by itself every hour.
#
# Settings in .env (all optional):
#   BACKUP_DIR=/var/backups/postiz   where backups are kept
#   BACKUP_KEEP_DAYS=14              older backups are deleted
#   BACKUP_REMOTE=name:bucket/path   also copy each backup off this server
#                                    with rclone (see README)
set -euo pipefail
cd "$(dirname "$0")"
umask 077

[[ -f .env ]] || { echo "No .env here. Is Postiz installed?" >&2; exit 1; }
env_get() { { grep -E "^$1=" .env || true; } | tail -1 | cut -d= -f2-; }
DEST="${BACKUP_DIR:-$(env_get BACKUP_DIR)}"; DEST="${DEST:-/var/backups/postiz}"
KEEP="$(env_get BACKUP_KEEP_DAYS)"; KEEP="${KEEP:-14}"
REMOTE="$(env_get BACKUP_REMOTE)"
DB=postiz-postgres
UPLOADS=postiz_postiz-uploads
[[ "$KEEP" =~ ^[0-9]+$ ]] || { echo "BACKUP_KEEP_DAYS must be a number." >&2; exit 1; }

log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }
db_running() { [[ "$(docker inspect -f '{{.State.Status}}' "$DB" 2>/dev/null || true)" == running ]]; }
# Run a shell command in a throwaway container that can see the uploads volume.
uploads_sh() { docker run --rm -i -v "$UPLOADS:/uploads$1" --entrypoint sh "$(docker inspect -f '{{.Config.Image}}' "$DB")" -c "$2"; }

backup() {
  db_running || die "The database container ($DB) is not running. Start Postiz first: docker compose up -d"
  mkdir -p "$DEST"; chmod 700 "$DEST"
  local work file
  work="$(mktemp -d "$DEST/.work.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  file="$DEST/postiz-$(date +%Y%m%d-%H%M%S).tar.gz"

  docker exec "$DB" pg_dump -U postiz --clean --if-exists --no-owner postiz > "$work/db.sql" \
    || die "Database dump failed."
  grep -q 'PostgreSQL database dump complete' < <(tail -n 5 "$work/db.sql") \
    || die "Database dump is incomplete."
  uploads_sh ":ro" 'tar -C /uploads -cf - .' > "$work/uploads.tar" || die "Could not save uploads."
  cp .env "$work/env"

  tar -C "$work" -czf "$file.part" db.sql uploads.tar env
  gzip -t "$file.part" || die "Backup file is corrupt."
  mv "$file.part" "$file"
  rm -rf "$work"; trap - EXIT
  log "Backup saved: $file ($(du -h "$file" | cut -f1))"

  find "$DEST" -maxdepth 1 -name 'postiz-*.tar.gz' -mtime "+$KEEP" -delete
  find "$DEST" -maxdepth 1 -name '.work.*' -mmin +120 -exec rm -rf {} + 2>/dev/null || true

  if [[ -n "$REMOTE" ]]; then
    command -v rclone >/dev/null || die "BACKUP_REMOTE is set but rclone is not installed (sudo apt-get install -y rclone)."
    rclone copy "$file" "$REMOTE" || die "Backup was saved here but could NOT be copied to $REMOTE."
    rclone delete "$REMOTE" --include 'postiz-*.tar.gz' --min-age "${KEEP}d" || true
    log "Copied to $REMOTE"
  fi
}

restore() {
  local file="${1:-}" work
  [[ -n "$file" && -f "$file" ]] || die "Usage: ./backup.sh restore /var/backups/postiz/postiz-....tar.gz"
  gzip -t "$file" || die "$file is corrupt."
  db_running || die "The database container ($DB) is not running. Start Postiz first: docker compose up -d"
  if [[ "${RESTORE_YES:-}" != 1 ]]; then
    printf 'This REPLACES all current Postiz data with %s.\nType "restore" to continue: ' "$file"
    read -r answer
    [[ "$answer" == restore ]] || die "Cancelled."
  fi
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  tar -C "$work" -xzf "$file" db.sql uploads.tar env
  grep -q 'PostgreSQL database dump complete' < <(tail -n 5 "$work/db.sql") || die "The backup's database dump is incomplete."

  log "Stopping Postiz"
  docker compose stop postiz >/dev/null
  log "Restoring database"
  docker exec "$DB" psql -q -U postiz -d postgres -v ON_ERROR_STOP=1 \
    -c 'DROP DATABASE IF EXISTS postiz WITH (FORCE)' -c 'CREATE DATABASE postiz OWNER postiz' >/dev/null
  docker exec -i "$DB" psql -q -U postiz -d postiz -v ON_ERROR_STOP=1 < "$work/db.sql" >/dev/null \
    || die "Database restore failed. Postiz is stopped; fix the error and run restore again."
  log "Restoring uploads"
  uploads_sh "" 'find /uploads -mindepth 1 -delete && tar -C /uploads -xf -' < "$work/uploads.tar" \
    || die "Could not restore uploads."
  # Postiz encrypts stored channel logins with JWT_SECRET, so the restored
  # database only works with the secret it was saved with.
  local old_jwt tmp line
  old_jwt="$({ grep -E '^JWT_SECRET=' "$work/env" || true; } | tail -1 | cut -d= -f2-)"
  if [[ -z "$old_jwt" ]]; then
    log "WARNING: the backup holds no JWT_SECRET; connected channels may need reconnecting."
  elif [[ "$old_jwt" != "$(env_get JWT_SECRET)" ]]; then
    cp .env .env.bak
    tmp="$(mktemp)"
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" == JWT_SECRET=* ]] && line="JWT_SECRET=$old_jwt"
      printf '%s\n' "$line"
    done < .env > "$tmp"
    grep -q '^JWT_SECRET=' "$tmp" || printf 'JWT_SECRET=%s\n' "$old_jwt" >> "$tmp"
    cat "$tmp" > .env; rm -f "$tmp"; chmod 600 .env
    log "JWT_SECRET restored from the backup (previous .env kept as .env.bak)"
  fi
  log "Starting Postiz"
  docker compose up -d >/dev/null
  rm -rf "$work"; trap - EXIT
  log "Restore finished. Other settings in the backup (social app keys) were not applied; to see them: tar -xzOf $file env"
}

case "${1:-}" in
  "") backup ;;
  restore) restore "${2:-}" ;;
  list) ls -lh "$DEST"/postiz-*.tar.gz 2>/dev/null || echo "No backups in $DEST yet." ;;
  -h|--help) sed -n '2,17p' "$0" ;;
  *) echo "Unknown command: $1 (see --help)" >&2; exit 1 ;;
esac
