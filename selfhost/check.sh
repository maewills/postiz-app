#!/usr/bin/env bash
# Health check for a running self-hosted Postiz.
#
#   ./check.sh            checks containers, web app, API and background worker
#   ./check.sh --signup   also creates a throwaway account to prove sign-up,
#                         login and the unlocked (free, unlimited) plan work.
#                         Only use --signup while DISABLE_REGISTRATION=false.
#
# Exit code 0 = everything passed.
set -uo pipefail
cd "$(dirname "$0")"

SIGNUP=0
[[ "${1:-}" == "--signup" ]] && SIGNUP=1

[[ -f .env ]] || { echo "No .env yet. Run ./setup.sh first." >&2; exit 1; }
PORT="$(grep -E '^POSTIZ_PORT=' .env | cut -d= -f2)"
BASE="http://127.0.0.1:${PORT:-4007}"
TIMEOUT="${CHECK_TIMEOUT:-300}"

pass=0; fail=0
ok()  { echo "  ✔ $*"; pass=$((pass + 1)); }
bad() { echo "  ✘ $*"; fail=$((fail + 1)); }

wait_for() { # wait_for <description> <command...>
  local what="$1"; shift
  local start=$SECONDS
  until "$@" >/dev/null 2>&1; do
    if (( SECONDS - start > TIMEOUT )); then bad "$what (gave up after ${TIMEOUT}s)"; return 1; fi
    sleep 5
  done
  ok "$what ($((SECONDS - start))s)"
}

echo "Postiz health check — $BASE"

echo "Containers"
for c in postiz postiz-postgres postiz-redis temporal temporal-postgresql temporal-elasticsearch; do
  state="$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null || echo missing)"
  [[ "$state" == running ]] && ok "$c running" || bad "$c is $state"
done

echo "Services"
wait_for "Temporal ready" sh -c "docker inspect -f '{{.State.Health.Status}}' temporal | grep -q healthy"
wait_for "Web app answers" sh -c "curl -fsS -o /dev/null '$BASE/auth/login'"
wait_for "API answers" sh -c "curl -fsS '$BASE/api/auth/can-register'"
wait_for "Background worker connected to Temporal" sh -c \
  "docker exec temporal sh -c 'temporal task-queue describe --task-queue main --address \$(hostname -i):7233' | grep -q '@'"

if (( SIGNUP )); then
  echo "Sign-up and plan"
  email="selfhost-check-$(date +%s)@example.com"
  hdrs="$(mktemp)"
  code="$(curl -sS -o /dev/null -D "$hdrs" -w '%{http_code}' -H 'Content-Type: application/json' \
    -d "{\"email\":\"$email\",\"password\":\"Check-$(date +%s)!\",\"company\":\"Self-host check\",\"provider\":\"LOCAL\"}" \
    "$BASE/api/auth/register")"
  # On http (NOT_SECURED=true) Postiz returns auth in headers; on https it
  # only sets cookies. Accept either.
  hval() { grep -i "^$1:" "$hdrs" | head -1 | cut -d' ' -f2 | tr -d '\r'; }
  cval() { grep -i '^set-cookie:' "$hdrs" | grep -o "$1=[^;]*" | head -1 | cut -d= -f2- | tr -d '\r'; }
  token="$(hval auth)"; [[ -n "$token" ]] || token="$(cval auth)"
  org="$(hval showorg)"; [[ -n "$org" ]] || org="$(cval showorg)"
  rm -f "$hdrs"
  if [[ "$code" == 200 && -n "$token" ]]; then ok "account created ($email)"; else bad "sign-up failed (HTTP $code)"; fi
  if [[ -n "$token" ]]; then
    self="$(curl -sS -H "auth: $token" ${org:+-H "showorg: $org"} "$BASE/api/user/self")"
    echo "$self" | grep -q '"tier":"ULTIMATE"' && ok "plan is ULTIMATE (no paywall)" || bad "unexpected plan: $self"
    echo "$self" | grep -q '"totalChannels":10000' && ok "unlimited channels" || bad "channel limit not unlimited"
  fi
fi

echo
echo "$pass passed, $fail failed"
(( fail == 0 ))
