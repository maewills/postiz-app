#!/usr/bin/env bash
# Runs the patch tests against a checkout of the pinned Postiz release that
# already has the patches applied and its dependencies installed:
#
#   git clone --depth 1 --branch <pinned tag> https://github.com/gitroomhq/postiz-app /tmp/src
#   for p in selfhost/patches/*.patch; do git -C /tmp/src apply "$PWD/$p"; done
#   (cd /tmp/src && pnpm install --frozen-lockfile --ignore-scripts)
#   selfhost/patches/tests/run.sh /tmp/src
set -euo pipefail
SRC="${1:?Usage: run.sh /path/to/patched/postiz-source}"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
cd "$SRC"
status=0
for test in "$HERE"/*.test.ts; do
  name="$(basename "$test" .test.ts)"
  # Bundle from inside the source tree so its path aliases and packages resolve.
  cp "$test" "$SRC/.selfhost-$name.test.ts"
  ./node_modules/.bin/esbuild ".selfhost-$name.test.ts" --bundle --platform=node \
    --packages=external --tsconfig=tsconfig.base.json --log-level=error \
    --outfile="$SRC/.selfhost-$name.test.cjs" || status=1
  rm -f "$SRC/.selfhost-$name.test.ts"
  [[ -f "$SRC/.selfhost-$name.test.cjs" ]] && { node "$SRC/.selfhost-$name.test.cjs" || status=1; }
  rm -f "$SRC/.selfhost-$name.test.cjs"
done
exit "$status"
