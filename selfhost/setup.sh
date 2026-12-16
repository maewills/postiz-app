#!/usr/bin/env bash
# Creates selfhost/.env with fresh random secrets and your Postiz URL.
#
#   ./setup.sh                          # local: http://localhost:4007
#   ./setup.sh https://postiz.me.com    # public https address
#   ./setup.sh --force [URL]            # overwrite an existing .env
#
# Safe to read: it only writes .env next to this script.
set -euo pipefail

cd "$(dirname "$0")"

FORCE=0
URL=""
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) URL="$arg" ;;
  esac
done

if [[ -f .env && $FORCE -eq 0 ]]; then
  echo "selfhost/.env already exists. Use --force to replace it (secrets change," >&2
  echo "so only do that before your first start, or after 'docker compose down -v')." >&2
  exit 1
fi

PORT=4007
URL="${URL:-http://localhost:$PORT}"
URL="${URL%/}"
if [[ ! "$URL" =~ ^https?://[^/]+$ ]]; then
  echo "URL must look like http://localhost:4007 or https://postiz.example.com (no path)." >&2
  exit 1
fi

# Port from a local URL like http://localhost:5050
if [[ "$URL" =~ ^http://(localhost|127\.0\.0\.1|[0-9.]+):([0-9]+)$ ]]; then
  PORT="${BASH_REMATCH[2]}"
fi

rand() {
  # Random letters+digits; works on macOS and Linux without extra tools.
  # Reads a finite chunk first so 'set -o pipefail' never sees SIGPIPE.
  local out=""
  while [[ ${#out} -lt ${1:-48} ]]; do
    out+="$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "${out:0:${1:-48}}"
}

JWT="$(rand 64)"
PGPASS="$(rand 32)"
TPASS="$(rand 32)"

tmp="$(mktemp)"
while IFS= read -r line || [[ -n "$line" ]]; do
  case "$line" in
    MAIN_URL=*) line="MAIN_URL=$URL" ;;
    FRONTEND_URL=*) line="FRONTEND_URL=$URL" ;;
    NEXT_PUBLIC_BACKEND_URL=*) line="NEXT_PUBLIC_BACKEND_URL=$URL/api" ;;
    POSTIZ_PORT=*) line="POSTIZ_PORT=$PORT" ;;
    JWT_SECRET=*) line="JWT_SECRET=$JWT" ;;
    POSTGRES_PASSWORD=*) line="POSTGRES_PASSWORD=$PGPASS" ;;
    TEMPORAL_DB_PASSWORD=*) line="TEMPORAL_DB_PASSWORD=$TPASS" ;;
    NOT_SECURED=*) [[ "$URL" == https://* ]] && line="# NOT_SECURED=true  (off: you are on https)" ;;
  esac
  printf '%s\n' "$line"
done < .env.example > "$tmp"

mv "$tmp" .env
chmod 600 .env

echo "Created selfhost/.env"
echo "  Postiz URL : $URL"
echo "  Local port : $PORT"
echo
echo "Next:  cd selfhost && docker compose up -d"
echo "Then open $URL and create your account (first start takes ~2 minutes)."
