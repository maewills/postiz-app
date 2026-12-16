#!/bin/sh
# Docker health check for the postiz container (mounted read-only).
#
# Healthy when the API answers. Postiz's backend sometimes hangs during
# startup without ever opening its port (upstream gitroomhq/postiz-app#2026).
# If the backend process has been up 2+ minutes and still doesn't answer,
# restart just that process. pm2 brings it back in ~15 seconds.

node -e 'fetch("http://127.0.0.1:3000/",{signal:AbortSignal.timeout(5000)}).then(()=>process.exit(0),()=>process.exit(1))' && exit 0

for d in /proc/[0-9]*; do
  case "$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)" in
    node\ *dist/apps/backend/src/main.js*) pid="${d#/proc/}" ;;
  esac
done

if [ -n "${pid:-}" ]; then
  age=$(( $(date +%s) - $(stat -c %Y "/proc/$pid") ))
  if [ "$age" -gt 120 ]; then
    echo "backend silent for ${age}s, restarting it"
    pm2 restart backend >/dev/null 2>&1
  fi
fi
exit 1
