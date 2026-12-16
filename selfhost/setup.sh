#!/usr/bin/env bash
# Creates or updates selfhost/.env.
#
#   ./setup.sh                            # new install at http://localhost:4007
#   ./setup.sh https://postiz.me.com      # new install at a public https address
#   ./setup.sh --set-url https://x.com    # change the address of an EXISTING
#                                         # install; keeps passwords and settings
#   ./setup.sh --force [URL]              # start over with new secrets (only
#                                         # after 'docker compose down -v')
#
# Safe to read: it only writes .env next to this script.
set -euo pipefail

cd "$(dirname "$0")"

MODE=new
URL=""
for arg in "$@"; do
  case "$arg" in
    --force) MODE=force ;;
    --set-url) MODE=set-url ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $arg (see --help)" >&2; exit 1 ;;
    *) URL="$arg" ;;
  esac
done

if [[ $MODE == set-url && -z "$URL" ]]; then
  echo "Usage: ./setup.sh --set-url https://postiz.example.com" >&2
  exit 1
fi

URL="${URL:-http://localhost:4007}"
URL="${URL%/}"
if [[ ! "$URL" =~ ^https?://[^/]+$ ]]; then
  echo "URL must look like http://localhost:4007 or https://postiz.example.com (no path)." >&2
  exit 1
fi

# A local URL like http://localhost:5050 also sets the port.
PORT=""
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

OFF_LINE="# NOT_SECURED=true  (off: you are on https)"

# rewrite <source> <new secrets: 0|1>  → prints the new .env to stdout
rewrite() {
  local src="$1" secrets="$2" saw_secure=0 line
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      MAIN_URL=*) line="MAIN_URL=$URL" ;;
      FRONTEND_URL=*) line="FRONTEND_URL=$URL" ;;
      NEXT_PUBLIC_BACKEND_URL=*) line="NEXT_PUBLIC_BACKEND_URL=$URL/api" ;;
      POSTIZ_PORT=*) [[ -n "$PORT" ]] && line="POSTIZ_PORT=$PORT" ;;
      NOT_SECURED=*|"$OFF_LINE")
        saw_secure=1
        if [[ "$URL" == https://* ]]; then line="$OFF_LINE"; else line="NOT_SECURED=true"; fi ;;
    esac
    if [[ $secrets == 1 ]]; then
      case "$line" in
        JWT_SECRET=*) line="JWT_SECRET=$(rand 64)" ;;
        POSTGRES_PASSWORD=*) line="POSTGRES_PASSWORD=$(rand 32)" ;;
        TEMPORAL_DB_PASSWORD=*) line="TEMPORAL_DB_PASSWORD=$(rand 32)" ;;
      esac
    fi
    printf '%s\n' "$line"
  done < "$src"
  if [[ $saw_secure == 0 && "$URL" == http://* ]]; then
    printf 'NOT_SECURED=true\n'
  fi
}

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

case "$MODE" in
  set-url)
    [[ -f .env ]] || { echo "No .env yet. Run ./setup.sh $URL instead." >&2; exit 1; }
    cp .env .env.bak
    rewrite .env 0 > "$tmp"
    msg="Updated selfhost/.env (old copy in .env.bak). Passwords and settings kept."
    ;;
  *)
    if [[ -f .env && $MODE == new ]]; then
      echo "selfhost/.env already exists." >&2
      echo "  Change the address:  ./setup.sh --set-url https://postiz.example.com" >&2
      echo "  Start over:          docker compose down -v && ./setup.sh --force" >&2
      exit 1
    fi
    rewrite .env.example 1 > "$tmp"
    msg="Created selfhost/.env with new random secrets."
    ;;
esac

mv "$tmp" .env
trap - EXIT
chmod 600 .env

echo "$msg"
echo "  Postiz URL : $URL"
echo "  Local port : $(grep -E '^POSTIZ_PORT=' .env | cut -d= -f2)"
echo
if [[ $MODE == set-url ]]; then
  echo "Next:  docker compose up -d   (restarts Postiz with the new address)"
else
  echo "Next:  docker compose up -d"
  echo "Then open $URL and create your account (first start takes ~2 minutes)."
fi
