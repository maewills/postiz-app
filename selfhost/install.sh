#!/usr/bin/env bash
# One-command Postiz install for a fresh cloud server (Ubuntu/Debian, x86 or ARM).
# Made for Oracle Cloud Always Free; works on any VPS with 4 GB+ RAM.
#
#   curl -fsSL https://raw.githubusercontent.com/maewills/postiz-app/main/selfhost/install.sh \
#     | sudo bash -s -- --email you@example.com
#
# With no domain you get https://postiz.<your-ip>.sslip.io (free HTTPS, no
# domain to buy). Your account is created BEFORE Postiz goes public, and
# sign-up is closed for everyone else. Options:
#
#   --email you@example.com       your login (asked for if missing)
#   --domain postiz.example.com   your own domain (point its A record here first)
#   --tunnel-token TOKEN          Cloudflare Tunnel instead of opening ports 80/443
#   --image IMAGE                 Docker image (default: official Postiz build;
#                                 your fork: ghcr.io/maewills/postiz-app:latest)
#   --no-harden                   skip server hardening (SSH, auto-updates, fail2ban)
#   --repo URL --branch NAME      where to get this kit (default: maewills/postiz-app main)
#   --dir PATH                    install folder (default /opt/postiz)
#
# Safe to run again: it updates the code and keeps your data, passwords,
# address and HTTPS mode (to leave a tunnel, empty CLOUDFLARE_TUNNEL_TOKEN in .env).
set -euo pipefail

REPO="https://github.com/maewills/postiz-app.git"
BRANCH="main"
DIR="/opt/postiz"
DOMAIN=""
TUNNEL_TOKEN=""
IMAGE=""
EMAIL=""
HARDEN=1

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
    -h|--help) sed -n '2,22p' "$0" 2>/dev/null || true; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 1 ;;
  esac
done

say()  { printf '\n\033[1;35m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root: curl -fsSL <url> | sudo bash -s -- --email you@example.com"
command -v apt-get >/dev/null || die "This installer supports Ubuntu/Debian. Elsewhere, follow selfhost/README.md by hand."

mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
(( mem_mb >= 3500 )) || die "This server has ${mem_mb} MB RAM; Postiz needs about 4 GB. On Oracle pick Ampere A1, 2 OCPU / 12 GB."

# ---------------------------------------------------------------- packages
say "Installing Docker and git"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq git curl ca-certificates >/dev/null
if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
systemctl enable --now docker >/dev/null 2>&1 || true
docker compose version >/dev/null || die "Docker Compose did not install correctly."

# Elasticsearch (used by the scheduler) wants this kernel setting.
if (( $(sysctl -n vm.max_map_count 2>/dev/null || echo 0) < 262144 )); then
  sysctl -qw vm.max_map_count=262144 || true
  echo 'vm.max_map_count=262144' > /etc/sysctl.d/99-postiz.conf
fi

# ---------------------------------------------------------------- hardening
if (( HARDEN )); then
  say "Hardening the server (auto security updates, fail2ban, SSH keys only)"
  apt-get install -y -qq unattended-upgrades fail2ban >/dev/null
  echo -e 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";' \
    > /etc/apt/apt.conf.d/20auto-upgrades
  systemctl enable --now fail2ban >/dev/null 2>&1 || true

  # Turn off SSH passwords — but only if someone can already log in with a
  # key, so this can never lock you out.
  if find /root/.ssh /home/*/.ssh -name authorized_keys -size +0 2>/dev/null | grep -q .; then
    mkdir -p /etc/ssh/sshd_config.d
    cat > /etc/ssh/sshd_config.d/10-postiz-hardening.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
    if sshd -t 2>/dev/null; then
      systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
    else
      rm -f /etc/ssh/sshd_config.d/10-postiz-hardening.conf
      warn "Skipped SSH changes (config test failed)."
    fi
  else
    warn "No SSH keys found, so SSH password login was left as is."
  fi
fi

# ---------------------------------------------------------------- code
say "Getting Postiz setup files ($BRANCH)"
if [[ -d "$DIR/.git" ]]; then
  git -C "$DIR" fetch -q --depth 1 origin "$BRANCH"
  git -C "$DIR" checkout -q -B "$BRANCH" FETCH_HEAD
else
  git clone -q --depth 1 --branch "$BRANCH" "$REPO" "$DIR"
fi
chmod 700 "$DIR"
cd "$DIR/selfhost"

# ---------------------------------------------------------------- address
# On an update, keep the saved address and HTTPS mode unless options say otherwise.
env_get() { grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2-; }
if [[ -f .env ]]; then
  [[ -z "$DOMAIN" ]] && DOMAIN="$(env_get POSTIZ_DOMAIN)"
  [[ -z "$TUNNEL_TOKEN" ]] && TUNNEL_TOKEN="$(env_get CLOUDFLARE_TUNNEL_TOKEN)"
fi
MODE=caddy
[[ -n "$TUNNEL_TOKEN" ]] && MODE=tunnel
if [[ $MODE == caddy && -z "$DOMAIN" ]]; then
  ip=$(curl -fsS4 --max-time 10 https://api.ipify.org || curl -fsS4 --max-time 10 https://ifconfig.me || true)
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Could not find this server's public IP. Re-run with --domain."
  DOMAIN="postiz.${ip//./-}.sslip.io"
fi
[[ $MODE == tunnel && -z "$DOMAIN" ]] && die "With --tunnel-token also pass --domain (the hostname you set on the tunnel)."
URL="https://$DOMAIN"

set_env() { # set_env KEY VALUE — update or add a line in .env
  local k="$1" v="$2" tmp
  if grep -qE "^$k=" .env; then
    tmp=$(mktemp)
    awk -v k="$k" -v v="$v" 'BEGIN{FS=OFS="="} $1==k {print k "=" v; next} {print}' .env > "$tmp"
    cat "$tmp" > .env; rm -f "$tmp"
  else
    printf '%s=%s\n' "$k" "$v" >> .env
  fi
}

say "Configuring $URL"
if [[ -f .env ]]; then ./setup.sh --set-url "$URL" >/dev/null; else ./setup.sh "$URL" >/dev/null; fi
set_env POSTIZ_DOMAIN "$DOMAIN"
set_env POSTIZ_BIND 127.0.0.1
set_env DISABLE_REGISTRATION true
[[ -n "$TUNNEL_TOKEN" ]] && set_env CLOUDFLARE_TUNNEL_TOKEN "$TUNNEL_TOKEN"
[[ -n "$IMAGE" ]] && set_env POSTIZ_IMAGE "$IMAGE"
# Start PRIVATE first (no public entry point) until your account exists.
set_env COMPOSE_PROFILES ""
chmod 600 .env

# ---------------------------------------------------------------- start (private)
say "Starting Postiz privately (first start downloads ~3 GB, allow 3-5 minutes)"
docker compose pull -q --ignore-pull-failures 2>/dev/null || true
docker compose up -d --remove-orphans
if ! CHECK_TIMEOUT=600 ./check.sh >/dev/null; then
  ./check.sh || die "Postiz did not start. See: cd $DIR/selfhost && docker compose logs postiz"
fi

# ---------------------------------------------------------------- your account
PORT="$(grep -E '^POSTIZ_PORT=' .env | cut -d= -f2)"
LOCAL="http://127.0.0.1:${PORT:-4007}"
if curl -fsS "$LOCAL/api/auth/can-register" | grep -q '"register":true'; then
  if [[ -z "$EMAIL" ]]; then
    if [[ -r /dev/tty ]]; then
      read -r -p "Email for your Postiz login: " EMAIL </dev/tty
    fi
    [[ -n "$EMAIL" ]] || die "No email given. Re-run with --email you@example.com"
  fi
  [[ "$EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || die "That doesn't look like an email: $EMAIL"
  PASS="$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-20)"
  body=$(printf '{"email":"%s","password":"%s","company":"Postiz","provider":"LOCAL"}' "$EMAIL" "$PASS")
  code=$(curl -sS -o /tmp/postiz-reg.$$ -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$LOCAL/api/auth/register")
  if [[ "$code" != 200 ]]; then
    cat /tmp/postiz-reg.$$ >&2; rm -f /tmp/postiz-reg.$$
    die "Could not create your account (HTTP $code)."
  fi
  rm -f /tmp/postiz-reg.$$
  umask 077
  printf 'Postiz: %s\nEmail: %s\nPassword: %s\n\nChange this password in Postiz settings, then delete this file.\n' \
    "$URL" "$EMAIL" "$PASS" > /root/postiz-first-login.txt
  NEW_ACCOUNT=1
else
  NEW_ACCOUNT=0
fi
curl -fsS "$LOCAL/api/auth/can-register" | grep -q '"register":false' \
  || die "Sign-up is still open; refusing to go public. Check DISABLE_REGISTRATION in .env."

# ---------------------------------------------------------------- go public
if [[ $MODE == caddy ]] && command -v iptables >/dev/null; then
  # Oracle's Ubuntu images block everything but SSH with iptables, on top
  # of the cloud "security list". Open only 80/443.
  for rule in "tcp 80" "tcp 443" "udp 443"; do
    set -- $rule
    iptables -C INPUT -p "$1" --dport "$2" -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p "$1" --dport "$2" -j ACCEPT
  done
  if command -v netfilter-persistent >/dev/null; then netfilter-persistent save >/dev/null 2>&1 || true
  elif [[ -d /etc/iptables ]]; then iptables-save > /etc/iptables/rules.v4 || true; fi
fi

say "Going public at $URL"
set_env COMPOSE_PROFILES "$MODE"
docker compose up -d --remove-orphans

ok=0
for _ in $(seq 1 30); do
  if curl -fs -o /dev/null --max-time 10 "$URL/auth/login"; then ok=1; break; fi
  sleep 10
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
  exit 1
fi

echo
echo "  ✅ Postiz is live:  $URL"
if (( NEW_ACCOUNT )); then
  echo "     Email:    $EMAIL"
  echo "     Password: $PASS"
  echo "     (also saved in /root/postiz-first-login.txt — change it after logging in, then delete that file)"
fi
echo
echo "  Sign-up is closed to everyone else."
echo "  Social app callback URLs:  $URL/integrations/social/<platform>"
echo "  Settings: $DIR/selfhost/.env   Health check: cd $DIR/selfhost && ./check.sh"
