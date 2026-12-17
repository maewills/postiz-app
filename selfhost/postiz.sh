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
  why [minutes]          recent errors, e.g. why a channel would not connect
                         (last 30 minutes by default; safe to share)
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

# Hide secrets in log output, so it is safe to paste into a chat or an issue.
# Social networks echo keys back in their error messages ("Invalid
# client_secret: abc..."), so this hides (1) every secret saved in .env,
# wherever it appears, and (2) anything shaped like a secret or a token.
redact() {
  awk '
    FNR == NR {
      eq = index($0, "=")
      if (eq > 1 && $0 !~ /^[ \t]*#/) {
        k = substr($0, 1, eq - 1); v = substr($0, eq + 1)
        gsub(/^["\047]|["\047]$/, "", v)
        if (k ~ /SECRET|PASSWORD|TOKEN|KEY/ && length(v) >= 6) secret[++n] = v
      }
      next
    }
    {
      for (i = 1; i <= n; i++) {
        out = ""; len = length(secret[i])
        while ((at = index($0, secret[i])) > 0) {
          out = out substr($0, 1, at - 1) "[hidden]"
          $0 = substr($0, at + len)
        }
        $0 = out $0
      }
      print; fflush()
    }
  ' "$([[ -f .env ]] && echo .env || echo /dev/null)" - |
  sed -u -E \
    -e 's/([A-Za-z_-]*(secret|token|password|passwd|api[_-]?key)[A-Za-z_-]*["\x27\\]*[[:space:]]*[:=][[:space:]]*["\x27\\]*)(Bearer[[:space:]]+)?[^][:space:]"\x27\\&,;}]+/\1[hidden]/Ig' \
    -e 's/(Bearer|Basic)[[:space:]]+[^[:space:]"\x27\\,;]+/\1 [hidden]/Ig' \
    -e 's/([?&]code=)[^&[:space:]"\x27\\]+/\1[hidden]/Ig' \
    -e 's/eyJ[A-Za-z0-9_.-]{10,}/[hidden]/g' \
    -e 's/\b[0-9a-fA-F]{24,}\b/[hidden]/g' \
    -e 's/[A-Za-z0-9_-]{32,}/[hidden]/g'
}

cmd="${1:-help}"; [[ $# -gt 0 ]] && shift
case "$cmd" in
  status|ps) docker compose ps ;;
  check) ./check.sh "$@" ;;
  why)
    mins="${1:-30}"
    [[ "$mins" =~ ^[0-9]+$ ]] || { echo "Usage: sudo postiz why [minutes]" >&2; exit 1; }
    found="$(docker compose logs --no-color --since "${mins}m" postiz 2>&1 |
      { grep -iE 'fail|error|exception|invalid|denied|unauthori[sz]ed|refused|expired' || true; } |
      redact | tail -n 40)"
    if [[ -n "$found" ]]; then
      printf '%s\n' "$found"
      echo; echo "(Secrets are hidden. This is safe to share.)"
    else
      echo "No errors in the last $mins minutes. Try the action again, then run this straight after."
    fi
    ;;
  logs) docker compose logs -f --no-color --tail 100 "${1:-postiz}" 2>&1 | redact ;;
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
