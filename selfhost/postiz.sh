#!/usr/bin/env bash
# Everyday commands for a self-hosted Postiz. install.sh installs this as
# the `postiz` command, so you never need to cd into the install folder.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

usage() {
  cat <<'HELP'
Usage: sudo postiz <command>

  status                 what's running
  check                  health, security and backup check
  logs [service]         live logs (default: postiz; Ctrl+C to stop)
  restart                restart Postiz
  set KEY=VALUE ...      save settings (e.g. social app keys) and apply them
  set KEY                same, but asks for the value so it stays out of
                         your shell history
  get KEY                show one setting
  edit                   open the settings file in an editor, then apply
  backup                 back up now
  backups                list backups
  restore FILE           replace all data with a backup
  update [options]       update this kit and Postiz (backs up first);
                         options are passed to the installer, e.g. --domain
HELP
}

# Changing these by hand breaks logins, the database or HTTPS.
PROTECTED=" JWT_SECRET POSTGRES_PASSWORD TEMPORAL_DB_PASSWORD MAIN_URL FRONTEND_URL NEXT_PUBLIC_BACKEND_URL POSTIZ_DOMAIN COMPOSE_PROFILES "

need_env() { [[ -f .env ]] || { echo "Postiz is not set up yet (no .env)." >&2; exit 1; }; }
check_key() {
  [[ "$1" =~ ^[A-Z][A-Z0-9_]*$ ]] || { echo "'$1' is not a setting name (use capitals, e.g. LINKEDIN_CLIENT_ID)." >&2; exit 1; }
}
set_one() { # set_one KEY VALUE
  local k="$1" v="$2" tmp line found=0
  check_key "$k"
  if [[ "$PROTECTED" == *" $k "* ]]; then
    echo "$k is managed by the installer. To change your address: sudo postiz update --domain new.yourdomain.com" >&2; exit 1
  fi
  [[ "$v" != *$'\n'* ]] || { echo "The value for $k must be a single line." >&2; exit 1; }
  tmp="$(mktemp)"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$k="* ]]; then line="$k=$v"; found=1; fi
    printf '%s\n' "$line"
  done < .env > "$tmp"
  (( found )) || printf '%s=%s\n' "$k" "$v" >> "$tmp"
  cat "$tmp" > .env; rm -f "$tmp"; chmod 600 .env
  echo "  saved $k"
}

cmd="${1:-help}"; [[ $# -gt 0 ]] && shift
case "$cmd" in
  status|ps) docker compose ps ;;
  check) ./check.sh "$@" ;;
  logs) docker compose logs -f --tail 100 "${1:-postiz}" ;;
  restart) docker compose restart postiz ;;
  set)
    need_env
    [[ $# -gt 0 ]] || { echo "Usage: sudo postiz set KEY=VALUE [KEY=VALUE ...]" >&2; exit 1; }
    # Check everything first so a typo saves nothing.
    for a in "$@"; do check_key "${a%%=*}"; done
    cp .env .env.bak
    for a in "$@"; do
      if [[ "$a" == *=* ]]; then
        set_one "${a%%=*}" "${a#*=}"
      else
        read -r -s -p "Value for $a (hidden): " v </dev/tty; echo
        set_one "$a" "$v"
      fi
    done
    docker compose up -d
    echo "Applied. Postiz takes about a minute to come back."
    ;;
  get)
    need_env; check_key "${1:-}"
    { grep -E "^$1=" .env || true; } | tail -1 | cut -d= -f2-
    ;;
  edit)
    need_env; cp .env .env.bak
    "${EDITOR:-nano}" .env
    docker compose up -d
    ;;
  backup) ./backup.sh ;;
  backups) ./backup.sh list ;;
  restore) ./backup.sh restore "$@" ;;
  update) exec bash ./install.sh "$@" ;;
  help|-h|--help) usage ;;
  *) echo "Unknown command: $cmd" >&2; usage >&2; exit 1 ;;
esac
