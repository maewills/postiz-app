#!/usr/bin/env bash
# One-command Postiz install for a fresh cloud server (Ubuntu/Debian, x86 or ARM).
# Made for Oracle Cloud Always Free, works on any VPS with 4 GB+ RAM.
#
#   curl -fsSL https://raw.githubusercontent.com/maewills/postiz-app/main/selfhost/install.sh | sudo bash
#
# With no options you get https://postiz.<your-ip>.sslip.io — free HTTPS with
# no domain to buy. Options (after "sudo bash -s --" when piping):
#
#   --domain postiz.example.com   your own domain (point its A record here first)
#   --tunnel-token TOKEN          use Cloudflare Tunnel instead of opening 80/443
#   --image IMAGE                 Docker image (default: official Postiz build;
#                                 your fork: ghcr.io/maewills/postiz-app:latest)
#   --repo URL --branch NAME      where to get this kit (default: maewills/postiz-app main)
#   --dir PATH                    install folder (default /opt/postiz)
#
# Safe to run again: it updates the code, keeps your data and passwords.
set -euo pipefail

REPO="https://github.com/maewills/postiz-app.git"
BRANCH="main"
DIR="/opt/postiz"
DOMAIN=""
TUNNEL_TOKEN=""
IMAGE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain) DOMAIN="${2:?}"; shift 2 ;;
    --tunnel-token) TUNNEL_TOKEN="${2:?}"; shift 2 ;;
    --image) IMAGE="${2:?}"; shift 2 ;;
    --repo) REPO="${2:?}"; shift 2 ;;
    --branch) BRANCH="${2:?}"; shift 2 ;;
    --dir) DIR="${2:?}"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0" 2>/dev/null || true; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 1 ;;
  esac
done

say()  { printf '\n\033[1;35m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root: curl -fsSL <url> | sudo bash"
command -v apt-get >/dev/null || die "This installer supports Ubuntu/Debian. On other systems follow selfhost/README.md by hand."

# ---------------------------------------------------------------- checks
mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
if (( mem_mb < 3500 )); then
  die "This server has ${mem_mb} MB RAM; Postiz needs about 4 GB. On Oracle pick Ampere A1 with 2 OCPU / 12 GB."
fi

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

# ---------------------------------------------------------------- code
say "Getting Postiz setup files ($BRANCH)"
if [[ -d "$DIR/.git" ]]; then
  git -C "$DIR" fetch -q --depth 1 origin "$BRANCH"
  git -C "$DIR" checkout -q -B "$BRANCH" FETCH_HEAD
else
  git clone -q --depth 1 --branch "$BRANCH" "$REPO" "$DIR"
fi
cd "$DIR/selfhost"

# ---------------------------------------------------------------- address
MODE=caddy
[[ -n "$TUNNEL_TOKEN" ]] && MODE=tunnel

if [[ $MODE == caddy && -z "$DOMAIN" ]]; then
  ip=$(curl -fsS4 --max-time 10 https://api.ipify.org || curl -fsS4 --max-time 10 https://ifconfig.me || true)
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Could not find this server's public IP. Re-run with --domain."
  DOMAIN="postiz.${ip//./-}.sslip.io"
fi
if [[ $MODE == tunnel && -z "$DOMAIN" ]]; then
  die "With --tunnel-token also pass --domain (the public hostname you set on the tunnel)."
fi
URL="https://$DOMAIN"

# set_env KEY VALUE  — update or add a line in .env
set_env() {
  local k="$1" v="$2"
  if grep -qE "^$k=" .env; then
    local tmp; tmp=$(mktemp)
    awk -v k="$k" -v v="$v" 'BEGIN{FS=OFS="="} $1==k {print k "=" v; next} {print}' .env > "$tmp"
    cat "$tmp" > .env; rm -f "$tmp"
  else
    printf '%s=%s\n' "$k" "$v" >> .env
  fi
}

say "Configuring $URL"
if [[ -f .env ]]; then
  ./setup.sh --set-url "$URL" >/dev/null
else
  ./setup.sh "$URL" >/dev/null
fi
set_env COMPOSE_PROFILES "$MODE"
set_env POSTIZ_DOMAIN "$DOMAIN"
[[ -n "$TUNNEL_TOKEN" ]] && set_env CLOUDFLARE_TUNNEL_TOKEN "$TUNNEL_TOKEN"
[[ -n "$IMAGE" ]] && set_env POSTIZ_IMAGE "$IMAGE"
chmod 600 .env

# ---------------------------------------------------------------- firewall
# Oracle's Ubuntu images block everything but SSH with iptables, on top of
# the cloud "security list". Open 80/443 here; the security list is a
# console step (see README).
if [[ $MODE == caddy ]] && command -v iptables >/dev/null; then
  say "Opening ports 80 and 443 in the server firewall"
  for p in 80 443; do
    iptables -C INPUT -p tcp --dport $p -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport $p -j ACCEPT
  done
  iptables -C INPUT -p udp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p udp --dport 443 -j ACCEPT
  if command -v netfilter-persistent >/dev/null; then
    netfilter-persistent save >/dev/null 2>&1 || true
  elif [[ -d /etc/iptables ]]; then
    iptables-save > /etc/iptables/rules.v4 || true
  fi
fi

# ---------------------------------------------------------------- start
say "Starting Postiz (first start downloads ~3 GB, allow 3-5 minutes)"
docker compose pull -q --ignore-pull-failures 2>/dev/null || true
docker compose up -d --remove-orphans

say "Waiting for everything to come up"
if ! CHECK_TIMEOUT=600 ./check.sh; then
  warn "Postiz did not pass its health check. See: cd $DIR/selfhost && docker compose logs postiz"
  exit 1
fi

if [[ $MODE == caddy ]]; then
  say "Checking HTTPS at $URL"
  ok=0
  for _ in $(seq 1 30); do
    if curl -fsS -o /dev/null --max-time 10 "$URL/auth/login"; then ok=1; break; fi
    sleep 10
  done
  if (( ! ok )); then
    warn "Postiz runs, but $URL is not reachable from the internet yet."
    warn "Open ports 80 and 443 in Oracle Cloud: Networking > Virtual cloud networks >"
    warn "your VCN > Security Lists > Default > Add Ingress Rules (0.0.0.0/0, TCP 80,443)."
    warn "Then run this installer again."
    exit 1
  fi
fi

cat <<EOF

  ✅ Postiz is live:  $URL

  1. Open it and create your account.
  2. Lock sign-ups:   cd $DIR/selfhost && sed -i 's/^DISABLE_REGISTRATION=.*/DISABLE_REGISTRATION=true/' .env && docker compose up -d
  3. Social app callback URLs:  $URL/integrations/social/<platform>

  Settings live in $DIR/selfhost/.env  (re-run this installer to update)
EOF
