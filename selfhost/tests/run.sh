#!/usr/bin/env bash
# Tests for the self-host kit. Run as root:  sudo bash selfhost/tests/run.sh
#
# Part 1 runs setup.sh and install.sh against fake system commands
# (tests/stubs) inside a scratch folder, so nothing on this machine changes.
# Part 2 runs a real backup and restore against a throwaway Postgres
# container; it is skipped when Docker is not available.
set -uo pipefail

KIT="$(cd "$(dirname "$0")/.." && pwd)"
STUBS="$KIT/tests/stubs"
REAL_PATH="$PATH"
REAL_DOCKER="$(command -v docker || true)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

pass=0; fail=0
ok()  { echo "  ✔ $*"; pass=$((pass + 1)); }
bad() { echo "  ✘ $*"; fail=$((fail + 1)); }
t()   { local what="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi; }
has() { grep -qF -- "$2" "$1"; }      # has FILE TEXT
hasnt() { ! grep -qF -- "$2" "$1"; }
fails() { ! "$@"; }

# A small git repo holding the kit, standing in for GitHub.
REPO="$T/repo"
mkdir -p "$REPO/dynamicconfig"
cp -R "$KIT" "$REPO/selfhost"
rm -f "$REPO/selfhost/.env" "$REPO/selfhost/.env.bak"
git -C "$REPO" init -q -b main
git -C "$REPO" -c user.email=t@t -c user.name=t add -A
git -C "$REPO" -c user.email=t@t -c user.name=t commit -qm kit

# new_box NAME: a fresh pretend server. Sets BOX, DIR, ENVF, OUT.
new_box() {
  BOX="$T/$1"; DIR="$BOX/opt"; ENVF="$DIR/selfhost/.env"; OUT="$BOX/out"
  mkdir -p "$BOX/state" "$BOX/root/root/.ssh" "$BOX/backups"
  echo "ssh-ed25519 AAAA test" > "$BOX/root/root/.ssh/authorized_keys"
}
# install ARGS...: run the installer in the current box; output goes to $OUT.
install() {
  PATH="$STUBS:$REAL_PATH" STUB_STATE="$BOX/state" POSTIZ_TEST_ROOT="$BOX/root" \
    BACKUP_DIR="$BOX/backups" PUBLIC_WAIT_TRIES=2 PUBLIC_WAIT_SLEEP=0 DB_WAIT_SLEEP=0 \
    bash "$KIT/install.sh" --repo "$REPO" --dir "$DIR" "$@" > "$OUT" 2>&1 </dev/null
}
events() { cat "$BOX/state/events" 2>/dev/null; }

# ------------------------------------------------------------------ setup.sh
echo "setup.sh"
S="$T/setup"; cp -R "$KIT" "$S"; rm -f "$S/.env" "$S/.env.bak"
t "creates .env for an https address" "$S/setup.sh" https://postiz.example.com
t ".env is private (600)" test "$(stat -c %a "$S/.env")" = 600
t "address is written" has "$S/.env" "NEXT_PUBLIC_BACKEND_URL=https://postiz.example.com/api"
t "secrets are generated" hasnt "$S/.env" "__GENERATE__"
t "JWT secret is 64 characters" grep -qE '^JWT_SECRET=[A-Za-z0-9]{64}$' "$S/.env"
t "https turns NOT_SECURED off" bash -c "! grep -qE '^NOT_SECURED=' '$S/.env'"
t "no image override by default (pinned version applies)" grep -qE '^POSTIZ_IMAGE=$' "$S/.env"
jwt="$(grep ^JWT_SECRET= "$S/.env")"
t "refuses to overwrite an existing .env" bash -c "! '$S/setup.sh' https://other.example.com"
t "--set-url changes the address" "$S/setup.sh" --set-url https://new.example.com
t "--set-url keeps the secrets" has "$S/.env" "$jwt"
t "--set-url wrote the new address" has "$S/.env" "MAIN_URL=https://new.example.com"
rm -f "$S/.env"; "$S/setup.sh" >/dev/null 2>&1
t "local http install keeps NOT_SECURED=true" has "$S/.env" "NOT_SECURED=true"
t "rejects an address with a path" bash -c "! '$S/setup.sh' --force https://x.example.com/app"

# ------------------------------------------------------------------ install.sh: refusals
echo "install.sh refuses unsafe or broken setups"
new_box refuse
t "no domain: stops" fails install --email me@example.com
install --email me@example.com; t "no domain: says how to fix it" has "$OUT" "--domain postiz.yourdomain.com"
t "nothing was started" test ! -f "$BOX/state/events"
for d in postiz.203-0-113-7.sslip.io 10.0.0.1.nip.io; do
  install --domain "$d"; t "$d: refused as a shared address" has "$OUT" "shared address"
done
install --domain mypostiz.duckdns.org; t "duckdns.org: refused (login cannot work)" has "$OUT" "login cannot work"
install --domain https://postiz.example.com; t "a URL instead of a domain: refused" has "$OUT" "is not a domain name"
install --domain 'postiz.example.com;reboot'; t "shell characters in the domain: refused" has "$OUT" "is not a domain name"
t "refusals happen before anything is installed" test ! -f "$BOX/state/log"

new_box dns
STUB_DNS=198.51.100.9 install --domain postiz.example.com --email me@example.com
t "domain pointing elsewhere: stops" has "$OUT" "not this server (203.0.113.7)"
t "domain pointing elsewhere: nothing started" test ! -f "$BOX/state/events"
STUB_DNS="" install --domain postiz.example.com --email me@example.com
t "domain with no DNS record: stops" has "$OUT" "add an A record"

new_box noeffect
STUB_REGISTER_NOEFFECT=1 install --domain postiz.example.com --email me@example.com
t "sign-up still open: refuses to go public" has "$OUT" "refusing to go public"
t "sign-up still open: never started the public entry point" bash -c "! grep -q 'UP profiles=caddy' '$BOX/state/events'"

new_box email
install --domain postiz.example.com --email 'a"b@example.com'
t "odd email: refused" has "$OUT" "doesn't look like an email"
install --domain postiz.example.com
t "no email and no terminal: stops with a hint" has "$OUT" "--email you@example.com"

# ------------------------------------------------------------------ install.sh: fresh install
echo "install.sh fresh install"
new_box fresh
t "installer succeeds" install --domain Postiz.Example.com --email me@example.com
t "starts private first, goes public only after the account exists" \
  test "$(events | tr '\n' '|')" = "UP profiles= account=no image=|REGISTER profiles=|UP profiles=caddy account=yes image=|"
t "account created with the given email" has "$BOX/state/register-body" '"email":"me@example.com"'
t "domain is lower-cased and saved" has "$ENVF" "POSTIZ_DOMAIN=postiz.example.com"
t "address saved" has "$ENVF" "FRONTEND_URL=https://postiz.example.com"
t "sign-up closed" has "$ENVF" "DISABLE_REGISTRATION=true"
t "app port is local only" has "$ENVF" "POSTIZ_BIND=127.0.0.1"
t ".env is private (600)" test "$(stat -c %a "$ENVF")" = 600
t "install folder is private (700)" test "$(stat -c %a "$DIR")" = 700
t "login saved for root only" test "$(stat -c %a "$BOX/root/root/postiz-first-login.txt")" = 600
t "printed password matches the one sent" bash -c "p=\$(sed -n 's/.*Password: *//p' '$OUT' | head -1); [[ \${#p} == 20 ]] && grep -qF \"\\\"password\\\":\\\"\$p\\\"\" '$BOX/state/register-body'"
t "'postiz' command installed for everyone" test "$(stat -c %a "$BOX/root/usr/local/bin/postiz")" = 755
t "'postiz' command points at the kit and asks for sudo" bash -c "grep -qF \"exec '$DIR/selfhost/postiz.sh'\" '$BOX/root/usr/local/bin/postiz' && grep -q 'exec sudo' '$BOX/root/usr/local/bin/postiz'"
pz() { PATH="$STUBS:$REAL_PATH" STUB_STATE="$BOX/state" "$DIR/selfhost/postiz.sh" "$@"; }
: > "$BOX/state/events"
t "postiz set saves several settings" pz set LINKEDIN_CLIENT_ID=abc 'LINKEDIN_CLIENT_SECRET=x=y z'
t "setting saved" has "$ENVF" "LINKEDIN_CLIENT_ID=abc"
t "value with = and spaces saved exactly" has "$ENVF" "LINKEDIN_CLIENT_SECRET=x=y z"
t "postiz set applies the change" test "$(events | wc -l)" = 1
t "existing key is replaced, not duplicated" bash -c "$(declare -f pz); STUBS='$STUBS' REAL_PATH='$REAL_PATH' BOX='$BOX' DIR='$DIR' pz set LINKEDIN_CLIENT_ID=new >/dev/null && [[ \$(grep -c '^LINKEDIN_CLIENT_ID=' '$ENVF') == 1 ]] && grep -q '^LINKEDIN_CLIENT_ID=new$' '$ENVF'"
t "postiz get reads it back" test "$(pz get LINKEDIN_CLIENT_ID)" = new
t ".env stays private after set" test "$(stat -c %a "$ENVF")" = 600
t "refuses to change installer-managed settings" fails pz set JWT_SECRET=oops
t "refuses a bad setting name" fails pz set 'bad name=1'
t "a typo saves nothing" bash -c "$(declare -f pz fails); STUBS='$STUBS' REAL_PATH='$REAL_PATH' BOX='$BOX' DIR='$DIR'; fails pz set GOOD_ONE=1 bad-key=2 && ! grep -q GOOD_ONE '$ENVF'"
t "unknown command fails with help" fails pz frobnicate
pz set THREADS_APP_SECRET=s3cr3t-in-env 'ODD_KEY=p@ss w/ord&more' >/dev/null
cat > "$BOX/state/logs" <<'LOGS'
postiz | Authentication failed for threads: ApplicationFailure: {"error":{"message":"Invalid client_secret: e1384afed2509630aaaabbbbccccdddd","type":"OAuthException"}}
postiz | POST https://graph.threads.net/oauth/access_token?client_id=123456&client_secret=abcdef12&code=AQBx-zz_9 failed
postiz | Error: bad header Authorization: Bearer tok_live_short1
postiz | Error: {"access_token":"EAAGm0PX4ZCpsBAKZCshortish","refresh_token": "r-1"}
postiz | error jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl rejected
postiz | Error: provider said s3cr3t-in-env is wrong, also p@ss w/ord&more
postiz | Error: raw token Zx9Qw8Er7Ty6Ui5Op4As3Df2Gh1Jk0LzXcVbNm
postiz | info everything is fine here
LOGS
pz why > "$BOX/why" 2>&1 || true
t "postiz why shows the error and its type" bash -c "grep -q 'Authentication failed for threads' '$BOX/why' && grep -q OAuthException '$BOX/why' && grep -q 'Invalid client_secret' '$BOX/why'"
t "postiz why leaves out ordinary lines" bash -c "! grep -q 'everything is fine' '$BOX/why'"
for leak in e1384afed2509630aaaabbbbccccdddd abcdef12 AQBx-zz_9 tok_live_short1 EAAGm0PX4ZCpsBAKZCshortish r-1 eyJhbGci c2lnbmF0dXJl s3cr3t-in-env 'p@ss w/ord&more' Zx9Qw8Er7Ty6Ui5Op4As3Df2Gh1Jk0LzXcVbNm; do
  t "postiz why hides '$leak'" bash -c "! grep -qF -- \"\$1\" '$BOX/why'" _ "$leak"
done
t "postiz why keeps non-secret ids" has "$BOX/why" "client_id=123456"
t "postiz logs hides secrets too" bash -c "$(declare -f pz); STUBS='$STUBS' REAL_PATH='$REAL_PATH' BOX='$BOX' DIR='$DIR'; out=\$(pz logs); grep -q 'everything is fine' <<<\"\$out\" && ! grep -qE 'e1384afed|s3cr3t-in-env|abcdef12' <<<\"\$out\""
t "postiz why says so when there is nothing" bash -c "$(declare -f pz); STUBS='$STUBS' REAL_PATH='$REAL_PATH' BOX='$BOX' DIR='$DIR'; : > '$BOX/state/logs'; pz why 5 | grep -q 'No errors in the last 5 minutes'"
t "postiz why refuses a bad time" fails pz why soon
t "postiz help lists commands" bash -c "'$DIR/selfhost/postiz.sh' help | grep -q 'set KEY=VALUE'"
t "nightly backup scheduled" has "$BOX/root/etc/cron.d/postiz-backup" "$DIR/selfhost/backup.sh"
t "SSH passwords turned off (a key exists)" has "$BOX/root/etc/ssh/sshd_config.d/10-postiz-hardening.conf" "PasswordAuthentication no"
t "opens only web ports in the firewall" bash -c "grep -c '^iptables -C INPUT' '$BOX/state/log' | grep -qx 3"
t "fresh install: no extra Caddy restart" test ! -f "$BOX/state/caddy"
t "reports the live address" has "$OUT" "Postiz is live:  https://postiz.example.com"

# ------------------------------------------------------------------ install.sh: update
echo "install.sh update (run again)"
secrets="$(grep -E '^(JWT_SECRET|POSTGRES_PASSWORD|TEMPORAL_DB_PASSWORD)=' "$ENVF")"
sed -i 's#^POSTIZ_IMAGE=.*#POSTIZ_IMAGE=ghcr.io/gitroomhq/postiz-app:latest#' "$ENVF"
echo "LINKEDIN_CLIENT_ID=my-own-key" >> "$ENVF"
: > "$BOX/state/events"; rm -f "$BOX/state/register-body"
t "update succeeds with no options" install
t "stays public during the update, no private phase" test "$(events | tr '\n' '|')" = "UP profiles=caddy account=yes image=|UP profiles=caddy account=yes image=|"
t "Caddy recreated so an updated Caddyfile takes effect" has "$BOX/state/caddy" "--force-recreate --no-deps caddy"
t "no second account is created" test ! -f "$BOX/state/register-body"
t "secrets unchanged" test "$(grep -E '^(JWT_SECRET|POSTGRES_PASSWORD|TEMPORAL_DB_PASSWORD)=' "$ENVF")" = "$secrets"
t "domain kept" has "$ENVF" "POSTIZ_DOMAIN=postiz.example.com"
t "your own settings kept" has "$ENVF" "LINKEDIN_CLIENT_ID=my-own-key"
t "old ':latest' setting moved to the pinned version" grep -qE '^POSTIZ_IMAGE=$' "$ENVF"
t "backup taken before updating" bash -c "ls '$BOX/backups'/postiz-*.tar.gz"
t "backup holds database, uploads and settings" bash -c "tar -tzf '$BOX/backups'/postiz-*.tar.gz | sort | tr '\n' ' ' | grep -qx 'db.sql env uploads.tar '"
t "backup is private (600)" bash -c "test \$(stat -c %a '$BOX/backups'/postiz-*.tar.gz) = 600"
t "--image is saved" install --image ghcr.io/me/postiz-app:v1
t "--image value in .env" has "$ENVF" "POSTIZ_IMAGE=ghcr.io/me/postiz-app:v1"
echo "# hand edit" >> "$DIR/selfhost/Caddyfile"
install; t "hand-edited kit file: stops with a clear message" has "$OUT" "edited by hand"
git -C "$DIR" checkout -q -- .
install --domain x.1-2-3-4.sslip.io; t "cannot switch to a shared address later" has "$OUT" "shared address"

new_box oldcopy
install --domain postiz.example.com --email me@example.com
rm -f "$BOX/root/usr/local/bin/postiz"
# The copy on the server is an older installer that stops right after
# downloading; the downloaded one must take over within the same run.
old="$BOX/old-install.sh"
sed '/^cd "\$DIR\/selfhost"$/,$d' "$KIT/install.sh" | sed '/POSTIZ_INSTALLER_CURRENT/,/^fi$/d' > "$old"
echo 'echo OLD-INSTALLER-CONTINUED; exit 0' >> "$old"
PATH="$STUBS:$REAL_PATH" STUB_STATE="$BOX/state" POSTIZ_TEST_ROOT="$BOX/root" BACKUP_DIR="$BOX/backups" \
  PUBLIC_WAIT_TRIES=2 PUBLIC_WAIT_SLEEP=0 DB_WAIT_SLEEP=0 bash "$old" --repo "$REPO" --dir "$DIR" > "$OUT" 2>&1 </dev/null
t "sanity: an installer without the hand-over stops early" has "$OUT" "OLD-INSTALLER-CONTINUED"
t "update hands over to the downloaded installer in one run" install
t "one run installs the newest steps (postiz command)" test -x "$BOX/root/usr/local/bin/postiz"
t "hand-over keeps the options" bash -c "$(declare -f install); STUBS='$STUBS' REAL_PATH='$REAL_PATH' BOX='$BOX' KIT='$KIT' REPO='$REPO' DIR='$DIR' OUT='$OUT' install --image ghcr.io/me/x:v9 && grep -q '^POSTIZ_IMAGE=ghcr.io/me/x:v9$' '$ENVF'"

new_box stopped
install --domain postiz.example.com --email me@example.com
rm -f "$BOX/state/started" "$BOX/backups"/*; : > "$BOX/state/events"
t "update of a stopped install succeeds" install
t "stopped install: database started first to back it up" test "$(events | head -1)" = "DBUP"
t "stopped install: backup taken before updating" bash -c "ls '$BOX/backups'/postiz-*.tar.gz"
rm -f "$BOX/state/started" "$BOX/backups"/*; : > "$BOX/state/events"
STUB_DB_BROKEN=1 install
t "database will not start: stops, nothing changed" has "$OUT" "nothing was changed"
t "database will not start: Postiz was not restarted" bash -c "! grep -q '^UP' '$BOX/state/events'"

new_box halfway
install --domain postiz.example.com --email me@example.com; rm -f "$BOX/state/account"; : > "$BOX/state/events"
t "re-run after an install that never made the account" install --email me@example.com
t "goes private again until the account exists" test "$(events | head -1)" = "UP profiles= account=no image="

# ------------------------------------------------------------------ install.sh: other modes
echo "install.sh other modes"
new_box tunnel
STUB_DNS=198.51.100.9 t "tunnel install succeeds without a DNS record here" install --domain postiz.example.com --email me@example.com --tunnel-token tok123
t "tunnel profile used" test "$(events | tail -1)" = "UP profiles=tunnel account=yes image="
t "tunnel token saved" has "$ENVF" "CLOUDFLARE_TUNNEL_TOKEN=tok123"
install --domain postiz.example.com --tunnel-token tok123
t "tunnel update: Caddy is not touched" test ! -f "$BOX/state/caddy"
t "no firewall ports opened in tunnel mode" bash -c "! grep -q '^iptables' '$BOX/state/log'"

new_box noharden
rm -f "$BOX/root/root/.ssh/authorized_keys"
t "--no-harden install succeeds" install --domain postiz.example.com --email me@example.com --no-harden
t "--no-harden leaves SSH alone" test ! -e "$BOX/root/etc/ssh"
new_box nokey
rm -f "$BOX/root/root/.ssh/authorized_keys"
install --domain postiz.example.com --email me@example.com
t "no SSH key: password login left on (no lock-out)" test ! -e "$BOX/root/etc/ssh/sshd_config.d/10-postiz-hardening.conf"

new_box down
STUB_PUBLIC_DOWN=1 install --domain postiz.example.com --email me@example.com
t "not reachable from outside: explains the Oracle ports" has "$OUT" "Add Ingress Rules"
t "not reachable: still tells you where the login is" has "$OUT" "postiz-first-login.txt"

t "--help works when piped (curl | bash)" bash -c "bash -s -- --help < '$KIT/install.sh' | grep -q -- '--domain postiz.yourdomain.com'"

# ------------------------------------------------------------------ real backup + restore
echo "backup.sh with a real database"
if [[ -z "$REAL_DOCKER" ]] || ! "$REAL_DOCKER" info >/dev/null 2>&1; then
  echo "  (skipped: Docker is not running here)"
elif "$REAL_DOCKER" inspect postiz-postgres >/dev/null 2>&1 || "$REAL_DOCKER" volume inspect postiz_postiz-uploads >/dev/null 2>&1; then
  echo "  (skipped: a real Postiz exists on this machine and tests must not touch it)"
else
  R="$T/real"; mkdir -p "$R/kit" "$R/bin" "$R/backups"
  cp "$KIT/backup.sh" "$R/kit/"; printf 'POSTGRES_PASSWORD=pw\nJWT_SECRET=original-secret\nBACKUP_KEEP_DAYS=7\n' > "$R/kit/.env"
  # Real docker, except 'docker compose' (there is no real Postiz stack here).
  printf '#!/usr/bin/env bash\n[[ "$1" == compose ]] && { echo "compose $*" >> "%s/compose.log"; exit 0; }\nexec "%s" "$@"\n' "$R" "$REAL_DOCKER" > "$R/bin/docker"
  chmod +x "$R/bin/docker"
  cleanup_real() { "$REAL_DOCKER" rm -fv postiz-postgres >/dev/null 2>&1; "$REAL_DOCKER" volume rm postiz_postiz-uploads >/dev/null 2>&1; }
  trap 'cleanup_real; rm -rf "$T"' EXIT
  pg() { "$REAL_DOCKER" exec -i postiz-postgres psql -qAt -U postiz -d postiz "$@"; }
  up() { "$REAL_DOCKER" run --rm -i -v postiz_postiz-uploads:/uploads --entrypoint sh postgres:17-alpine -c "$1"; }
  bk() { PATH="$R/bin:$REAL_PATH" BACKUP_DIR="$R/backups" RESTORE_YES=1 "$R/kit/backup.sh" "$@"; }

  for _ in 1 2 3 4 5; do "$REAL_DOCKER" pull -q postgres:17-alpine >/dev/null 2>&1 && break; sleep 15; done
  "$REAL_DOCKER" volume create postiz_postiz-uploads >/dev/null
  "$REAL_DOCKER" run -d --name postiz-postgres -e POSTGRES_USER=postiz -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=postiz postgres:17-alpine >/dev/null
  for _ in $(seq 1 60); do pg -c 'select 1' >/dev/null 2>&1 && break; sleep 1; done
  sleep 2; for _ in $(seq 1 30); do pg -c 'select 1' >/dev/null 2>&1 && break; sleep 1; done
  pg -c "create table posts(id int primary key, body text); insert into posts values (1,'hello'),(2,'scheduled ✨');"
  up 'mkdir -p /uploads/2026 && echo picture-bytes > /uploads/2026/cat.png'

  t "backup runs" bk
  file="$(ls "$R/backups"/postiz-*.tar.gz 2>/dev/null | head -1)"
  t "backup file is private (600)" test "$(stat -c %a "$file")" = 600
  t "backup folder is private (700)" test "$(stat -c %a "$R/backups")" = 700
  t "no work files left behind" bash -c "! ls -A '$R/backups' | grep -q '^\.work'"
  t "list shows it" bash -c "PATH='$R/bin:$REAL_PATH' BACKUP_DIR='$R/backups' '$R/kit/backup.sh' list | grep -q postiz-"

  # Lose data, then restore.
  pg -c "delete from posts where id=2; insert into posts values (3,'made after the backup'); create table junk(x int);"
  up 'rm -rf /uploads/2026 && echo stray > /uploads/stray.txt'
  sed -i 's/^JWT_SECRET=.*/JWT_SECRET=new-server-secret/' "$R/kit/.env"   # as on a new server
  t "restore runs" bk restore "$file"
  t "JWT_SECRET restored so saved channel logins still decrypt" has "$R/kit/.env" "JWT_SECRET=original-secret"
  t "other settings on this server are kept" has "$R/kit/.env" "BACKUP_KEEP_DAYS=7"
  t "deleted row is back" test "$(pg -c 'select body from posts where id=2')" = "scheduled ✨"
  t "rows made after the backup are gone" test "$(pg -c 'select count(*) from posts')" = 2
  t "tables made after the backup are gone" test "$(pg -c "select count(*) from pg_tables where tablename='junk'")" = 0
  t "uploaded file is back" test "$(up 'cat /uploads/2026/cat.png')" = picture-bytes
  t "files uploaded after the backup are gone" fails up 'test -e /uploads/stray.txt'
  t "Postiz is stopped during restore and started after" test "$(cut -d' ' -f2,3 "$R/compose.log" | tr '\n' '|')" = "compose stop|compose up|"

  touch -d '10 days ago' "$R/backups/postiz-20200101-000000.tar.gz"
  sleep 1; bk >/dev/null 2>&1
  t "backups older than BACKUP_KEEP_DAYS are deleted" test ! -e "$R/backups/postiz-20200101-000000.tar.gz"
  t "recent backups are kept" test "$(ls "$R/backups"/postiz-*.tar.gz | wc -l)" = 2
  echo garbage > "$R/bad.tar.gz"
  t "corrupt backup file is refused" bash -c "! PATH='$R/bin:$REAL_PATH' BACKUP_DIR='$R/backups' RESTORE_YES=1 '$R/kit/backup.sh' restore '$R/bad.tar.gz'"
  t "restore without confirmation is cancelled" bash -c "! echo no | PATH='$R/bin:$REAL_PATH' BACKUP_DIR='$R/backups' '$R/kit/backup.sh' restore '$file'"
  "$REAL_DOCKER" stop postiz-postgres >/dev/null
  t "backup fails loudly when the database is down" bash -c "! PATH='$R/bin:$REAL_PATH' BACKUP_DIR='$R/backups' '$R/kit/backup.sh'"
  cleanup_real
fi

# ------------------------------------------------------------------ real Caddy routing
echo "Caddyfile routing (real Caddy)"
if [[ -z "$REAL_DOCKER" ]] || ! "$REAL_DOCKER" info >/dev/null 2>&1; then
  echo "  (skipped: Docker is not running here)"
else
  C="$T/caddy"; mkdir -p "$C"; net="postiz-kit-test-$$"
  # A stand-in for the Postiz container that answers with the path it was asked for.
  printf ':5000 {\n\trespond "{uri}"\n}\n' > "$C/echo.Caddyfile"
  cleanup_caddy() { "$REAL_DOCKER" rm -f "$net-app" "$net-edge" >/dev/null 2>&1; "$REAL_DOCKER" network rm "$net" >/dev/null 2>&1; }
  cleanup_caddy
  "$REAL_DOCKER" network create "$net" >/dev/null
  "$REAL_DOCKER" run -d --name "$net-app" --network "$net" --network-alias postiz \
    -v "$C/echo.Caddyfile:/etc/caddy/Caddyfile:ro" caddy:2 >/dev/null
  "$REAL_DOCKER" run -d --name "$net-edge" --network "$net" -e POSTIZ_DOMAIN=:8080 \
    -v "$KIT/Caddyfile:/etc/caddy/Caddyfile:ro" caddy:2 >/dev/null
  get() { "$REAL_DOCKER" exec "$net-edge" wget -qO- "http://127.0.0.1:8080$1" 2>/dev/null; }
  for _ in $(seq 1 30); do [[ "$(get /ping)" == /ping ]] && break; sleep 1; done
  route() { t "$1  ->  $2" test "$(get "$1")" = "$2"; }
  route /auth/login /auth/login
  route /api/mcp/some-key /api/mcp/some-key
  route "/oauth/authorize?client_id=x" "/oauth/authorize?client_id=x"
  route /mcp-oauth-dynamic /api/mcp-oauth-dynamic
  route /.well-known/oauth-protected-resource/mcp-oauth-dynamic /api/.well-known/oauth-protected-resource/mcp-oauth-dynamic
  route /.well-known/oauth-authorization-server/mcp-oauth-dynamic /api/.well-known/oauth-authorization-server/mcp-oauth-dynamic
  route /.well-known/oauth-protected-resource /.well-known/oauth-protected-resource
  route /mcp-oauth-dynamic-other /mcp-oauth-dynamic-other
  cleanup_caddy
fi

echo
echo "$pass passed, $fail failed"
(( fail == 0 ))
