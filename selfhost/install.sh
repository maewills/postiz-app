#!/usr/bin/env bash
# One-command Postiz install for a fresh cloud server (Ubuntu/Debian, x86 or ARM).
# Made for Oracle Cloud Always Free; works on any VPS with 4 GB+ RAM.
# Run it again any time to update: it backs up first and keeps your data,
# passwords, address and HTTPS mode.
set -euo pipefail

usage() {
  cat <<'EOF'
Install or update Postiz on this server.

  curl -fsSL https://raw.githubusercontent.com/maewills/postiz-app/main/selfhost/install.sh \
    | sudo bash -s -- --domain postiz.yourdomain.com --email you@example.com

  --domain postiz.yourdomain.com  a name on a domain YOU own, with an A record
                                  pointing at this server (required the first time)
  --email you@example.com         your login (asked for if missing)
  --tunnel-token TOKEN            Cloudflare Tunnel instead of opening ports 80/443
  --image IMAGE                   run another Postiz build, e.g. your patched
                                  ghcr.io/maewills/postiz-app:v2.26.4-selfhost
  --no-harden                     leave SSH and automatic updates alone
  --skip-dns-check                don't verify the domain points at this server
  --repo URL --branch NAME        where to get this kit (default: maewills/postiz-app main)
  --dir PATH                      install folder (default /opt/postiz)

To leave tunnel mode later, empty CLOUDFLARE_TUNNEL_TOKEN in .env and run again.
EOF
}

REPO="https://github.com/maewills/postiz-app.git"
BRANCH="main"
DIR="/opt/postiz"
DOMAIN=""
TUNNEL_TOKEN=""
IMAGE=""
EMAIL=""
HARDEN=1
DNS_CHECK=1
# Tests point this at a scratch folder so nothing outside it is written.
ROOT="${POSTIZ_TEST_ROOT:-}"

ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --email) EMAIL="${2:?}"; shift 2 ;;
    --domain) DOMAIN="${2:?}"; shift 2 ;;
    --tunnel-token) TUNNEL_TOKEN="${2:?}"; shift 2 ;;
    --image) IMAGE="${2:?}"; shift 2 ;;
    --repo) REPO="${2:?}"; shift 2 ;;
    --branch) BRANCH="${2:?}"; shift 2 ;;
    --dir) DIR="${2:?}"; shift 2 ;;
    --no-harden) HARDEN=0; shift ;;
    --skip-dns-check) DNS_CHECK=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 1 ;;
  esac
done

say()  { printf '\n\033[1;35m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

# Postiz stores your login in a cookie for the whole parent domain
# (postiz.example.com -> .example.com). On an address shared with strangers
# that either hands your login to every other site on it (sslip.io, nip.io)
# or makes the browser refuse the cookie so you can never log in (duckdns.org
# and other "public suffix" hosts). So: only a domain you own.
check_domain() {
  local d="$1"
  [[ "$d" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] \
    || die "'$d' is not a domain name. Use something like postiz.yourdomain.com (no https://, no path)."
  case "$d" in
    sslip.io|*.sslip.io|nip.io|*.nip.io|xip.io|*.xip.io|*.traefik.me|*.localtest.me|*.lvh.me)
      die "$d is a shared address: Postiz would send your login cookie to every other site on it. Use a domain you own (--domain postiz.yourdomain.com)." ;;
    *.duckdns.org|*.ddns.net|*.no-ip.org|*.dynu.net|*.freeddns.org|*.ts.net|*.ngrok.io|*.ngrok-free.app|*.trycloudflare.com|*.pages.dev|*.workers.dev|*.github.io|*.vercel.app|*.netlify.app)
      die "$d is on a shared public domain: browsers refuse Postiz's login cookie there, so login cannot work. Use a domain you own (--domain postiz.yourdomain.com)." ;;
  esac
}
DOMAIN="${DOMAIN,,}"
[[ -z "$DOMAIN" ]] || check_domain "$DOMAIN"
[[ -n "$DOMAIN" || -f "$DIR/selfhost/.env" ]] \
  || die "Pass --domain postiz.yourdomain.com (a name on a domain you own, pointing at this server)."

[[ $EUID -eq 0 ]] || die "Run as root: curl -fsSL <url> | sudo bash -s -- --domain postiz.yourdomain.com --email you@example.com"
command -v apt-get >/dev/null || die "This installer supports Ubuntu/Debian. Elsewhere, follow selfhost/README.md by hand."

mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
(( mem_mb >= 3500 )) || die "This server has ${mem_mb} MB RAM; Postiz needs about 4 GB. On Oracle pick Ampere A1, 2 OCPU / 12 GB."

# ---------------------------------------------------------------- packages
say "Installing Docker and git"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq git curl ca-certificates cron >/dev/null
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
systemctl enable --now docker >/dev/null 2>&1 || true
docker compose version >/dev/null || die "Docker Compose did not install correctly."

# Elasticsearch (used by the scheduler) wants this kernel setting.
if (( $(sysctl -n vm.max_map_count 2>/dev/null || echo 0) < 262144 )); then
  sysctl -qw vm.max_map_count=262144 || true
  mkdir -p "$ROOT/etc/sysctl.d"
  echo 'vm.max_map_count=262144' > "$ROOT/etc/sysctl.d/99-postiz.conf"
fi

# ---------------------------------------------------------------- hardening
if (( HARDEN )); then
  say "Hardening the server (automatic security updates, SSH keys only)"
  apt-get install -y -qq unattended-upgrades >/dev/null
  mkdir -p "$ROOT/etc/apt/apt.conf.d"
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
    > "$ROOT/etc/apt/apt.conf.d/20auto-upgrades"

  # Turn off SSH passwords, but only if someone can already log in with a
  # key, so this can never lock you out.
  keys="$(find "$ROOT/root/.ssh" "$ROOT"/home/*/.ssh -name authorized_keys -size +0 2>/dev/null || true)"
  if [[ -n "$keys" ]]; then
    mkdir -p "$ROOT/etc/ssh/sshd_config.d"
    conf="$ROOT/etc/ssh/sshd_config.d/10-postiz-hardening.conf"
    printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' > "$conf"
    if sshd -t 2>/dev/null; then
      systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
    else
      rm -f "$conf"
      warn "Skipped SSH changes (config test failed)."
    fi
  else
    warn "No SSH keys found, so SSH password login was left as is."
  fi
fi

# ---------------------------------------------------------------- code
say "Getting Postiz setup files ($BRANCH)"
if [[ -d "$DIR/.git" ]]; then
  if [[ -n "$(git -C "$DIR" status --porcelain --untracked-files=no)" ]]; then
    warn "These files in $DIR were edited by hand:"
    git -C "$DIR" status --short --untracked-files=no >&2
    die "Updating would overwrite them. Put settings in selfhost/.env instead, undo the edits with: sudo git -C $DIR checkout -- .   then run this again."
  fi
  git -C "$DIR" fetch -q --depth 1 origin "$BRANCH"
  git -C "$DIR" checkout -q -B "$BRANCH" FETCH_HEAD
else
  git clone -q --depth 1 --branch "$BRANCH" "$REPO" "$DIR"
fi
chmod 700 "$DIR"
# Continue with the installer that was just downloaded, not the copy that
# started this run (which may be older and miss newer steps).
if [[ -z "${POSTIZ_INSTALLER_CURRENT:-}" ]]; then
  export POSTIZ_INSTALLER_CURRENT=1
  exec bash "$DIR/selfhost/install.sh" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}
fi
cd "$DIR/selfhost"

# ---------------------------------------------------------------- address
env_get() { { grep -E "^$1=" .env 2>/dev/null || true; } | tail -1 | cut -d= -f2-; }
set_env() { # set_env KEY VALUE: update or add a line in .env
  local k="$1" v="$2" tmp line found=0
  tmp=$(mktemp)
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$k="* ]]; then line="$k=$v"; found=1; fi
    printf '%s\n' "$line"
  done < .env > "$tmp"
  (( found )) || printf '%s=%s\n' "$k" "$v" >> "$tmp"
  cat "$tmp" > .env; rm -f "$tmp"
}
can_register() { # prints true, false, or nothing when the API is not up
  local r; r="$(curl -fsS --max-time 10 "$LOCAL/api/auth/can-register" 2>/dev/null || true)"
  case "$r" in *'"register":true'*) echo true ;; *'"register":false'*) echo false ;; esac
}

# On an update, keep the saved address and HTTPS mode unless options say otherwise.
UPDATE=0
if [[ -f .env ]]; then
  UPDATE=1
  [[ -z "$DOMAIN" ]] && DOMAIN="$(env_get POSTIZ_DOMAIN)"
  [[ -z "$TUNNEL_TOKEN" ]] && TUNNEL_TOKEN="$(env_get CLOUDFLARE_TUNNEL_TOKEN)"
fi
[[ -n "$DOMAIN" ]] || die "Pass --domain postiz.yourdomain.com (a name on a domain you own, pointing at this server)."
check_domain "$DOMAIN"
MODE=caddy
[[ -n "$TUNNEL_TOKEN" ]] && MODE=tunnel
URL="https://$DOMAIN"

if [[ $MODE == caddy ]] && (( DNS_CHECK )); then
  ip="$(curl -fsS4 --max-time 10 https://api.ipify.org 2>/dev/null || curl -fsS4 --max-time 10 https://ifconfig.me 2>/dev/null || true)"
  dns="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' || true)"
  if [[ ! "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    warn "Could not find this server's public IP, so the DNS check was skipped."
  elif [[ " $dns" != *" $ip "* ]]; then
    die "$DOMAIN points to '${dns:-nothing}', not this server ($ip). Where the domain's DNS is managed, add an A record: $DOMAIN -> $ip (on Cloudflare set it to 'DNS only'), wait a minute, then run this again. HTTPS certificates cannot be issued until it does."
  fi
fi

# ---------------------------------------------------------------- settings
PORT="$(env_get POSTIZ_PORT)"
LOCAL="http://127.0.0.1:${PORT:-4007}"
HAS_ACCOUNT=0
if (( UPDATE )); then
  [[ "$(can_register)" == false ]] && HAS_ACCOUNT=1
  # Never update without a backup: Postiz changes the database on start.
  # If the stack is stopped, start just the database to take one.
  say "Backing up before the update"
  db_state() { docker inspect -f '{{.State.Status}}' postiz-postgres 2>/dev/null || true; }
  if [[ "$(db_state)" != running ]]; then
    docker compose up -d postiz-postgres >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do
      [[ "$(db_state)" == running ]] && docker exec postiz-postgres pg_isready -q -U postiz -d postiz 2>/dev/null && break
      sleep "${DB_WAIT_SLEEP:-2}"
    done
  fi
  [[ "$(db_state)" == running ]] \
    || die "Could not start the database to back it up, so nothing was changed. See: sudo postiz logs postiz-postgres"
  ./backup.sh || die "Backup failed, so nothing was changed. Fix the error above and run this again."
fi

say "Configuring $URL"
if (( UPDATE )); then ./setup.sh --set-url "$URL" >/dev/null; else ./setup.sh "$URL" >/dev/null; fi
set_env POSTIZ_DOMAIN "$DOMAIN"
set_env POSTIZ_BIND 127.0.0.1
set_env DISABLE_REGISTRATION true
[[ -n "$TUNNEL_TOKEN" ]] && set_env CLOUDFLARE_TUNNEL_TOKEN "$TUNNEL_TOKEN"
if [[ -n "$IMAGE" ]]; then
  set_env POSTIZ_IMAGE "$IMAGE"
elif [[ "$(env_get POSTIZ_IMAGE)" == "ghcr.io/gitroomhq/postiz-app:latest" ]]; then
  # Older versions of this kit followed ':latest'. Use the version
  # pinned in docker-compose.yml instead.
  set_env POSTIZ_IMAGE ""
fi
# Stay PRIVATE (no public entry point) until your account exists.
if (( HAS_ACCOUNT )); then set_env COMPOSE_PROFILES "$MODE"; else set_env COMPOSE_PROFILES ""; fi
chmod 600 .env

# The `postiz` command (see postiz.sh): the install folder is root-only, so
# this is how everyday commands are run without cd'ing into it.
mkdir -p "$ROOT/usr/local/bin"
printf '%s\n' '#!/bin/sh' '[ "$(id -u)" -eq 0 ] || exec sudo "$0" "$@"' "exec '$DIR/selfhost/postiz.sh' \"\$@\"" \
  > "$ROOT/usr/local/bin/postiz"
chmod 755 "$ROOT/usr/local/bin/postiz"

# Nightly backup at 03:17, kept 14 days (see backup.sh).
mkdir -p "$ROOT/etc/cron.d"
printf '%s\n' "17 3 * * * root $DIR/selfhost/backup.sh >> /var/log/postiz-backup.log 2>&1" > "$ROOT/etc/cron.d/postiz-backup"
chmod 644 "$ROOT/etc/cron.d/postiz-backup"

# ---------------------------------------------------------------- start
say "Starting Postiz (first start downloads ~3 GB, allow 3-5 minutes)"
docker compose pull -q --ignore-pull-failures 2>/dev/null || true
docker compose up -d
if ! CHECK_TIMEOUT=600 ./check.sh >/dev/null; then
  ./check.sh || die "Postiz did not start. See: sudo postiz logs"
fi

# ---------------------------------------------------------------- your account
NEW_ACCOUNT=0
PASS=""
if [[ "$(can_register)" == true ]]; then
  if [[ -z "$EMAIL" ]]; then
    if [[ -r /dev/tty ]]; then
      read -r -p "Email for your Postiz login: " EMAIL </dev/tty || true
    fi
    [[ -n "$EMAIL" ]] || die "No email given. Re-run with --email you@example.com"
  fi
  [[ "$EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "That doesn't look like an email: $EMAIL"
  PASS="$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-20)"
  out="$(mktemp)"
  code="$(printf '{"email":"%s","password":"%s","company":"Postiz","provider":"LOCAL"}' "$EMAIL" "$PASS" \
    | curl -sS -o "$out" -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @- "$LOCAL/api/auth/register" || true)"
  if [[ "$code" != 200 ]]; then
    cat "$out" >&2; rm -f "$out"
    die "Could not create your account (HTTP $code)."
  fi
  rm -f "$out"
  mkdir -p "$ROOT/root"
  ( umask 077
    printf 'Postiz: %s\nEmail: %s\nPassword: %s\n\nChange this password in Postiz settings, then delete this file.\n' \
      "$URL" "$EMAIL" "$PASS" > "$ROOT/root/postiz-first-login.txt" )
  NEW_ACCOUNT=1
fi
[[ "$(can_register)" == false ]] \
  || die "Sign-up is still open; refusing to go public. Check DISABLE_REGISTRATION in .env."

# ---------------------------------------------------------------- go public
if [[ $MODE == caddy ]] && command -v iptables >/dev/null; then
  # Oracle's Ubuntu images block everything but SSH with iptables, on top
  # of the cloud "security list". Open only 80/443.
  for rule in "tcp 80" "tcp 443" "udp 443"; do
    proto="${rule% *}"; dport="${rule#* }"
    iptables -C INPUT -p "$proto" --dport "$dport" -j ACCEPT 2>/dev/null \
      || iptables -I INPUT 1 -p "$proto" --dport "$dport" -j ACCEPT
  done
  if command -v netfilter-persistent >/dev/null; then netfilter-persistent save >/dev/null 2>&1 || true; fi
fi

say "Going public at $URL"
set_env COMPOSE_PROFILES "$MODE"
docker compose up -d
if [[ $MODE == caddy ]] && (( UPDATE )); then
  # A running Caddy keeps the Caddyfile it started with; recreate it so an
  # updated one takes effect (certificates are kept in its volume).
  docker compose up -d --force-recreate --no-deps caddy >/dev/null 2>&1 \
    || warn "Could not restart Caddy; run: docker compose up -d --force-recreate caddy"
fi

ok=0
for _ in $(seq 1 "${PUBLIC_WAIT_TRIES:-30}"); do
  if curl -fs -o /dev/null --max-time 10 "$URL/auth/login"; then ok=1; break; fi
  sleep "${PUBLIC_WAIT_SLEEP:-10}"
done
if (( ! ok )); then
  warn "Postiz runs, but $URL is not reachable from the internet yet."
  if [[ $MODE == caddy ]]; then
    warn "Open ports 80 and 443 in Oracle Cloud: Networking > Virtual cloud networks >"
    warn "your VCN > Security Lists > Default Security List > Add Ingress Rules:"
    warn "source 0.0.0.0/0, TCP, destination ports 80,443. Then run this installer again."
  else
    warn "Check the tunnel's Public Hostname points to http://postiz:5000."
  fi
  (( NEW_ACCOUNT )) && warn "Your new login is saved in /root/postiz-first-login.txt"
  exit 1
fi

echo
echo "  ✅ Postiz is live:  $URL"
if (( NEW_ACCOUNT )); then
  echo "     Email:    $EMAIL"
  echo "     Password: $PASS"
  echo "     (also saved in /root/postiz-first-login.txt; change it after logging in, then delete that file)"
fi
echo
echo "  Sign-up is closed to everyone else."
echo "  Backups: every night into /var/backups/postiz (see README to copy them off the server)."
echo "  Social app callback URLs:  $URL/integrations/social/<platform>"
echo "  Everyday commands: sudo postiz help   (health check: sudo postiz check)"
